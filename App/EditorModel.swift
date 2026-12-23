import SwiftUI

@MainActor
final class EditorModel: ObservableObject {
    enum Selection: Equatable {
        case none
        case point(PointRef)
        /// A place on a line where a point could be added.
        case place(list: Int, index: Int, lat: Double, lon: Double)
        case many([Int: [Int]])
    }

    enum Mode: Equatable {
        case browse
        /// Each tap on the map adds a point at `index`; going forward, the next one goes after it.
        case adding(list: Int, index: Int, forward: Bool)
        case area
        case rangeEnd(PointRef)
    }

    enum Camera: Equatable { case everything, point(lat: Double, lon: Double) }

    struct Export: Identifiable {
        let id = UUID()
        let url: URL
    }

    // Not @Published: that would copy every point on each edit. `changed()` announces changes instead.
    private(set) var editor: GPXEditor?
    private(set) var geometry: [ListGeometry] = []
    /// Goes up whenever the lines on the map need drawing again.
    private(set) var drawing = 0
    private(set) var fileName = ""
    private(set) var hasUnexportedChanges = false

    @Published var selection = Selection.none
    @Published var mode = Mode.browse
    @Published private(set) var camera = Camera.everything
    @Published private(set) var cameraRequest = 0
    @Published private(set) var busy = false
    @Published var message: String?
    @Published var fileWaiting: URL?
    @Published var export: Export?
    @AppStorage("satellite") var satellite = false

    private let store = SessionStore()
    private var saveTask: Task<Void, Never>?
    private var started = false
    /// False until the last session is back; a file opened before that waits in `early`.
    private var ready = false
    private var early: URL?

    var document: GPXDocument? { editor?.document }

    // MARK: Opening

    func start() async {
        guard !started else { return }
        started = true
        await restore()
        ready = true
        if let url = early { early = nil; requestOpen(url) }
    }

    private func restore() async {
        #if targetEnvironment(simulator)
        if let sample = ProcessInfo.processInfo.environment["GPX_SAMPLE"] {
            await load(name: "Sample.gpx") { Data(sample.utf8) }
            return
        }
        if let n = ProcessInfo.processInfo.environment["GPX_POINTS"].flatMap({ Int($0) }) {
            await load(name: "Long ride.gpx") {
                var s = "<gpx version=\"1.1\"><trk><trkseg>"
                for i in 0..<n {
                    let a = Double(i) / Double(n) * 60, r = 0.05 + 0.002 * a
                    s += "<trkpt lat=\"\(46 + r * sin(a))\" lon=\"\(7 + 1.4 * r * cos(a * 1.1))\"><time>\(GPXTime.format(1.7e9 + Double(i)))</time></trkpt>"
                }
                return Data((s + "</trkseg></trk></gpx>").utf8)
            }
            return
        }
        #endif
        busy = true
        let store = store
        let found = await Task.detached { store.load().map { ($0.0, $0.1, $0.0.document.lists.map(ListGeometry.init)) } }.value
        busy = false
        guard let (editor, info, geometry) = found else { return }
        show(editor, geometry, name: info.fileName, unexported: info.hasUnexportedChanges)
    }

    /// Asks first if it would replace edits that were never exported.
    func requestOpen(_ url: URL) {
        guard ready else { early = url; return }
        if hasUnexportedChanges { fileWaiting = url } else { open(url) }
    }

    func open(_ url: URL) {
        fileWaiting = nil
        Task {
            await load(name: url.lastPathComponent) {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                var failure: NSError?
                var result: Result<Data, Error> = .failure(GPXError.empty)
                // Coordinated, so a file still in iCloud is downloaded first.
                NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { u in
                    result = Result { try Data(contentsOf: u) }
                }
                if let failure { throw failure }
                return try result.get()
            }
        }
    }

    private func load(name: String, _ read: @escaping @Sendable () throws -> Data) async {
        busy = true
        defer { busy = false }
        do {
            let (editor, geometry) = try await Task.detached {
                let document = try GPXDocument(data: read())
                return (GPXEditor(document), document.lists.map(ListGeometry.init))
            }.value
            show(editor, geometry, name: name, unexported: false)
            save()
        } catch {
            message = "Couldn't open \(name). \(error.localizedDescription)"
        }
    }

    private func show(_ editor: GPXEditor, _ geometry: [ListGeometry], name: String, unexported: Bool) {
        self.editor = editor
        self.geometry = geometry
        fileName = name
        hasUnexportedChanges = unexported
        drawing += 1
        selection = .none
        mode = .browse
        look(at: .everything)
    }

    // MARK: Selecting

    func look(at c: Camera) {
        camera = c
        cameraRequest += 1
    }

    var selectedPoint: (ref: PointRef, point: GPXPoint)? {
        guard case .point(let ref) = selection, let p = editor?[ref] else { return nil }
        return (ref, p)
    }

    func title(of ref: PointRef) -> String {
        guard let document, let p = editor?[ref] else { return "" }
        return document.name(of: p) ?? "Point \(ref.index + 1)"
    }

    /// The points before and after, for drawing the line while dragging.
    func neighbours(of ref: PointRef) -> [GPXPoint] {
        guard let list = document?.lists[ref.list], list.isLine else { return [] }
        return [ref.index - 1, ref.index + 1].filter(list.points.indices.contains).map { list.points[$0] }
    }

    /// `x` and `y` in map points, `reach` how far a finger may miss.
    func tap(_ x: Double, _ y: Double, reach: Double) {
        guard let editor else { return }
        switch mode {
        case .area: break
        case .adding(let l, let index, let forward):
            let c = Self.rounded(Geo.unproject(x, y))
            edit { $0.insert(list: l, at: index, lat: c.lat, lon: c.lon).map { _ in [] } ?? [] }
            selection = .point(PointRef(list: l, index: index))
            mode = .adding(list: l, index: forward ? index + 1 : index, forward: forward)
        case .rangeEnd(let from):
            guard let hit = geometry[from.list].nearestPoint(x, y, within: reach) else { return }
            select(from: from, to: hit.index)
        case .browse:
            var best: (PointRef, Double)?
            for (l, g) in geometry.enumerated() {
                if let hit = g.nearestPoint(x, y, within: reach), hit.distance < best?.1 ?? .infinity {
                    best = (PointRef(list: l, index: hit.index), hit.distance)
                }
            }
            if let best { selection = .point(best.0); return }
            var place: (Selection, Double)?
            for (l, g) in geometry.enumerated() {
                if let hit = g.nearestPlaceOnLine(x, y, within: reach), hit.distance < place?.1 ?? .infinity {
                    let c = Self.rounded(Geo.unproject(hit.x, hit.y))
                    place = (.place(list: l, index: hit.index, lat: c.lat, lon: c.lon), hit.distance)
                }
            }
            selection = place?.0 ?? .none
            _ = editor
        }
    }

    func select(from a: PointRef, to index: Int) {
        mode = .browse
        selection = .many([a.list: Array(min(a.index, index)...max(a.index, index))])
    }

    func select(area: Box) {
        mode = .browse
        var found: [Int: [Int]] = [:]
        for (l, g) in geometry.enumerated() {
            let inside = g.points(in: area)
            if !inside.isEmpty { found[l] = inside }
        }
        selection = found.isEmpty ? .none : .many(found)
        if found.isEmpty { message = "There are no points in that area." }
    }

    // MARK: Editing

    func moveSelected(lat: Double, lon: Double) {
        guard let ref = selectedPoint?.ref else { return }
        let c = Self.rounded((lat, lon))
        edit { $0.move(ref, lat: c.lat, lon: c.lon) }
    }

    func update(_ ref: PointRef, _ v: PointValues) { edit { $0.update(ref, v) } }

    func addAtPlace() {
        guard case .place(let l, let index, let lat, let lon) = selection else { return }
        edit { _ = $0.insert(list: l, at: index, lat: lat, lon: lon); return [] }
        selection = .point(PointRef(list: l, index: index))
    }

    func startAdding(after: Bool) {
        guard let ref = selectedPoint?.ref else { return }
        mode = .adding(list: ref.list, index: after ? ref.index + 1 : ref.index, forward: after)
    }

    func deleteSelected() {
        switch selection {
        case .point(let ref): delete([ref.list: [ref.index]])
        case .many(let m): delete(m)
        default: break
        }
    }

    func delete(_ points: [Int: [Int]]) {
        selection = .none
        edit { $0.delete(points) }
    }

    func undo() { step { $0.undo() } }
    func redo() { step { $0.redo() } }

    private func step(_ f: (inout GPXEditor) -> Set<Int>) {
        // Indices can shift, so the selected point is found again by its identity.
        let chosen = selectedPoint
        selection = .none
        mode = .browse
        edit(f)
        if let chosen, let i = document?.lists[chosen.ref.list].points.firstIndex(where: { $0.id == chosen.point.id }) {
            selection = .point(PointRef(list: chosen.ref.list, index: i))
        }
    }

    private func edit(_ f: (inout GPXEditor) -> Set<Int>) {
        guard var e = editor else { return }
        // Give up the stored copy first, so arrays are changed in place.
        editor = nil
        let before = e.revision
        _ = f(&e)
        editor = e
        guard e.revision != before else { return }
        objectWillChange.send()
        geometry = e.document.lists.map(ListGeometry.init)
        drawing += 1
        hasUnexportedChanges = true
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.8))
            if !Task.isCancelled { self?.save() }
        }
    }

    /// Seven decimals is about a centimetre.
    private static func rounded(_ c: (lat: Double, lon: Double)) -> (lat: Double, lon: Double) {
        ((c.lat * 1e7).rounded() / 1e7, (c.lon * 1e7).rounded() / 1e7)
    }

    // MARK: Saving

    func saveNow() {
        guard saveTask != nil else { return }
        saveTask?.cancel()
        save(wait: true)
    }

    private func save(wait: Bool = false) {
        saveTask = nil
        guard let document else { return }
        store.save(document, name: fileName, unexported: hasUnexportedChanges, wait: wait) { error in
            Task { @MainActor [weak self] in self?.message = "Couldn't autosave. \(error.localizedDescription)" }
        }
    }

    var exportName: String {
        let base = (fileName as NSString).deletingPathExtension
        return (base.hasSuffix("-edited") ? base : base + "-edited") + ".gpx"
    }

    func prepareExport() {
        guard let document, !busy else { return }
        busy = true
        let name = exportName
        Task {
            defer { busy = false }
            do {
                let url = try await Task.detached {
                    let bytes = try document.serialized()
                    // Read it back before handing it over: a file that lost points must never leave the app.
                    if document.pointCount > 0 {
                        let check = try GPXDocument(bytes: bytes)
                        let count = { (d: GPXDocument) in d.lists.reduce(0) { $0 + $1.points.count } }
                        guard count(check) == count(document) else { throw GPXError.truncated }
                    }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                    try Data(bytes).write(to: url, options: .atomic)
                    return url
                }.value
                export = Export(url: url)
            } catch {
                message = "Couldn't export. \(error.localizedDescription)"
            }
        }
    }

    func exported() {
        hasUnexportedChanges = false
        objectWillChange.send()
        save()
    }
}
