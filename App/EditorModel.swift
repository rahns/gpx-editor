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

    /// New points are joined along roads or trails instead of straight.
    @AppStorage("followRoads") var follows = false
    @AppStorage("followBy") var travel = Travel.car
    @Published private(set) var isFollowing = false
    /// Why the last stretch is a straight line after all.
    @Published private(set) var followNote: String?

    private struct Stretch: Hashable { var from, to: UInt32 }
    /// How the way from one point to the next was found, for as long as the file is open.
    private var followed: [Stretch: Travel] = [:]
    /// The points in between that nobody put there by hand; only these ever make way for another road.
    private var pathPoints: Set<UInt32> = []
    private var waiting: [(stretch: Stretch, edit: Int)] = []
    private var followTask: Task<Void, Never>?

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
        forgetRoads()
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
        forgetRoads()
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
        case .adding:
            let c = Geo.unproject(x, y)
            add(c.lat, c.lon, name: nil)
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
        moved(ref)
    }

    func update(_ ref: PointRef, _ v: PointValues) {
        let before = editor?[ref]
        edit { $0.update(ref, v) }
        if let before, let p = editor?[ref] {
            pathPoints.remove(p.id)
            if before.lat != p.lat || before.lon != p.lon { moved(ref) }
        }
    }

    /// Adds a point where `mode` says the next one goes.
    private func add(_ lat: Double, _ lon: Double, name: String?) {
        guard case .adding(let l, let index, let forward) = mode else { return }
        let c = Self.rounded((lat, lon))
        edit { $0.insert(list: l, at: index, lat: c.lat, lon: c.lon, name: name).map { _ in [] } ?? [] }
        selection = .point(PointRef(list: l, index: index))
        mode = .adding(list: l, index: forward ? index + 1 : index, forward: forward)
        followNote = nil
        guard follows, let document, let id = editor?[PointRef(list: l, index: index)]?.id else { return }
        let points = document.lists[l].points
        let near = document.neighbours(of: index, in: l, skipping: pathPoints)
        // In the middle of a road that was filled in, both halves are found again.
        let inside = (near.before ?? index - 1) != index - 1 || (near.after ?? index + 1) != index + 1
        if let b = near.before, forward || inside { follow(points[b].id, id, by: travel) }
        if let a = near.after, !forward || inside { follow(id, points[a].id, by: travel) }
    }

    /// A place that was searched for.
    func add(_ place: Place) {
        if case .adding = mode {} else { addToEnd() }
        add(place.lat, place.lon, name: place.name)
        look(at: .point(lat: place.lat, lon: place.lon))
    }

    // MARK: Following roads

    private func moved(_ ref: PointRef) {
        guard let id = editor?[ref]?.id else { return }
        pathPoints.remove(id)
        followNote = nil
        for (s, way) in followed where s.from == id || s.to == id { follow(s.from, s.to, by: way) }
    }

    private func follow(_ from: UInt32, _ to: UInt32, by travel: Travel) {
        guard let editor else { return }
        let s = Stretch(from: from, to: to)
        followed[s] = travel
        waiting.removeAll { $0.stretch == s }
        waiting.append((s, editor.revision))
        isFollowing = true
        guard followTask == nil else { return }
        followTask = Task { [weak self] in
            // One at a time: Apple only answers so many questions a minute.
            while let self, let next = self.waiting.first {
                await self.findWay(next.stretch, edit: next.edit)
                if Task.isCancelled { return }
            }
            self?.followTask = nil
            self?.isFollowing = false
        }
    }

    /// The ends of a stretch as they are now, if there's nothing between them that someone put there.
    private func ends(_ s: Stretch) -> (GPXPoint, GPXPoint)? {
        guard let document, let at = document.stretch(s.from, s.to) else { return nil }
        let points = document.lists[at.list].points
        guard points[at.from + 1..<at.to].allSatisfy({ pathPoints.contains($0.id) }) else { return nil }
        return (points[at.from], points[at.to])
    }

    private func findWay(_ s: Stretch, edit: Int) async {
        guard let (a, b) = ends(s) else { waiting.removeAll { $0.stretch == s }; return }
        let way = followed[s] ?? travel
        var path: [(lat: Double, lon: Double)] = [], note: String?
        do {
            path = Path.simplified(try await Directions.path(from: (a.lat, a.lon), to: (b.lat, b.lon), by: way)).map(Self.rounded)
        } catch { note = Directions.explain(error, by: way) }
        guard !Task.isCancelled else { return }
        // Moved in the meantime: it's asked for again.
        guard let (c, d) = ends(s), c.lat == a.lat, c.lon == a.lon, d.lat == b.lat, d.lon == b.lon else { return }
        waiting.removeAll { $0.stretch == s }
        followNote = note
        let joins = editor?.revision == edit
        var change: Path.Change?
        self.edit { change = $0.setPath(from: s.from, to: s.to, path, after: edit); return [] }
        // Both sides of a point that was moved are undone together with it.
        if joins, let now = editor?.revision { for i in waiting.indices where waiting[i].edit == edit { waiting[i].edit = now } }
        guard let change else { return }
        pathPoints.formUnion(change.ids)
        keepPlace(change)
    }

    /// What's selected, and where the next point goes, stay with the same points when others come in before them.
    private func keepPlace(_ c: Path.Change) {
        func now(_ r: PointRef) -> PointRef? { r.list != c.list ? r : c.moved(r.index).map { PointRef(list: r.list, index: $0) } }
        switch selection {
        case .none: break
        case .point(let r): selection = now(r).map(Selection.point) ?? .none
        case .place(let l, _, _, _): if l == c.list { selection = .none }
        case .many(var m):
            m[c.list] = m[c.list]?.compactMap(c.moved)
            m = m.filter { !$0.value.isEmpty }
            selection = m.isEmpty ? .none : .many(m)
        }
        switch mode {
        case .browse, .area: break
        case .rangeEnd(let r): mode = now(r).map(Mode.rangeEnd) ?? .browse
        case .adding(let l, let i, let forward):
            guard l == c.list else { break }
            // Forward it follows the point before it, backward the one after.
            mode = .adding(list: l, index: forward ? (c.moved(i - 1) ?? c.from) + 1 : c.moved(i) ?? c.from + 1, forward: forward)
        }
    }

    private func stopFollowing() {
        followTask?.cancel()
        followTask = nil
        waiting = []
        isFollowing = false
        followNote = nil
    }

    private func forgetRoads() {
        stopFollowing()
        followed = [:]
        pathPoints = []
    }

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
        case .point(let ref):
            guard let document, document.lists[ref.list].isLine else { delete([ref.list: [ref.index]]); return }
            let points = document.lists[ref.list].points
            let near = document.neighbours(of: ref.index, in: ref.list, skipping: pathPoints)
            // At the end of the line the road to it goes too; in the middle, one is found that passes it by.
            let last = near.after == nil, first = near.before == nil
            let from = last ? near.before.map { $0 + 1 } ?? ref.index : ref.index
            let to = first ? near.after.map { $0 - 1 } ?? ref.index : ref.index
            delete([ref.list: Array(from...to)])
            if let b = near.before, let a = near.after, b < ref.index - 1, a > ref.index + 1, !pathPoints.contains(points[ref.index].id) {
                follow(points[b].id, points[a].id, by: followed[Stretch(from: points[b].id, to: points[ref.index].id)] ?? travel)
            }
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
        stopFollowing()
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
