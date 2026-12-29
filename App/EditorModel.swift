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
    @Published var busy = false
    @Published var message: String?
    @Published var export: Export?
    @AppStorage("satellite") var satellite = false

    private let store = SessionStore()
    private var saveTask: Task<Void, Never>?

    var document: GPXDocument? { editor?.document }

    /// Called when someone changes a point.
    var edited: (() -> Void)?

    // MARK: Opening

    /// Brings back what was open when the app was last closed.
    func restore() async {
        busy = true
        let store = store
        let found = await Task.detached { store.load().map { ($0.0, $0.1, $0.0.document.lists.map(ListGeometry.init)) } }.value
        busy = false
        guard let (editor, info, geometry) = found else { return }
        show(editor, geometry, name: info.fileName, unexported: info.hasUnexportedChanges)
    }

    func open(_ editor: GPXEditor, _ geometry: [ListGeometry], name: String) {
        show(editor, geometry, name: name, unexported: false)
        save()
    }

    static let blankName = "New Trip.gpx"

    /// A project without a file: ready for the first tap on the map.
    func openBlank() throws {
        let document = try GPXDocument.blank()
        open(GPXEditor(document), document.lists.map(ListGeometry.init), name: Self.blankName)
        addToEnd()
    }

    /// Nothing open any more.
    func clear() {
        saveTask?.cancel()
        saveTask = nil
        editor = nil
        geometry = []
        fileName = ""
        hasUnexportedChanges = false
        drawing += 1
        selection = .none
        mode = .browse
        store.clear()
        objectWillChange.send()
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

    /// The line that `addToEnd` goes on with.
    private var lastLine: Int? { document?.lists.lastIndex { $0.isLine } }
    var canAddToEnd: Bool { lastLine != nil }
    var hasPoints: Bool { document?.lists.contains { !$0.points.isEmpty } ?? false }

    func addToEnd() {
        guard let document, let l = lastLine else { return }
        selection = .none
        mode = .adding(list: l, index: document.lists[l].points.count, forward: true)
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
        edited?()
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
        if fileName == Self.blankName { return fileName }
        let base = (fileName as NSString).deletingPathExtension
        return (base.hasSuffix("-edited") ? base : base + "-edited") + ".gpx"
    }

    /// The file as it is now, read back to be sure: one that lost points must never leave the app.
    nonisolated static func bytes(of document: GPXDocument) throws -> [UInt8] {
        let bytes = try document.serialized()
        if document.pointCount > 0 {
            let check = try GPXDocument(bytes: bytes)
            let count = { (d: GPXDocument) in d.lists.reduce(0) { $0 + $1.points.count } }
            guard count(check) == count(document) else { throw GPXError.truncated }
        }
        return bytes
    }

    /// Writes the file somewhere it can be shared or saved from. Nil if that failed, after saying so.
    func makeFile() async -> URL? {
        guard let document, !busy else { return nil }
        guard hasPoints else { message = "There are no points to save yet."; return nil }
        busy = true
        defer { busy = false }
        let name = exportName
        do {
            return try await Task.detached {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
                try Data(Self.bytes(of: document)).write(to: url, options: .atomic)
                return url
            }.value
        } catch {
            message = "Couldn't save the GPX file. \(error.localizedDescription)"
            return nil
        }
    }

    func prepareExport() {
        Task { if let url = await makeFile() { export = Export(url: url) } }
    }

    func exported() {
        hasUnexportedChanges = false
        objectWillChange.send()
        save()
    }
}
