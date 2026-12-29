import Foundation

struct PointRef: Hashable, Sendable {
    var list: Int
    var index: Int
}

/// The values the edit form can change. Nil name or NaN number means "none".
struct PointValues: Equatable {
    var lat: Double
    var lon: Double
    var elevation: Double
    var time: Double
    var name: String?
}

/// Makes edits and undoes them. Every edit is stored as small reversible changes, not as a copy of the file.
struct GPXEditor: Sendable {
    enum Change: Sendable {
        case set(PointRef, old: GPXPoint, new: GPXPoint)
        /// Indices are ascending positions in the list that has the points.
        case insert(list: Int, indices: [Int], points: [GPXPoint])
        case remove(list: Int, indices: [Int], points: [GPXPoint])
        case name(UInt32, old: String?, new: String?)
    }

    struct Edit: Sendable {
        let label: String
        var changes: [Change]
    }

    private(set) var document: GPXDocument
    private(set) var undoStack: [Edit] = []
    private(set) var redoStack: [Edit] = []
    /// Goes up with every change, undo and redo.
    private(set) var revision = 0

    init(_ document: GPXDocument) { self.document = document }

    subscript(ref: PointRef) -> GPXPoint? {
        guard document.lists.indices.contains(ref.list),
              document.lists[ref.list].points.indices.contains(ref.index) else { return nil }
        return document.lists[ref.list].points[ref.index]
    }

    // MARK: Edits. Each returns the lists it changed.

    @discardableResult
    mutating func move(_ ref: PointRef, lat: Double, lon: Double) -> Set<Int> {
        guard let p = self[ref] else { return [] }
        return update(ref, PointValues(lat: lat, lon: lon, elevation: p.elevation, time: p.time,
                                       name: document.name(of: p)), label: "Move Point")
    }

    @discardableResult
    mutating func update(_ ref: PointRef, _ v: PointValues, label: String = "Edit Point") -> Set<Int> {
        guard let p = self[ref] else { return [] }
        var changes: [Change] = []
        let twin = linkedCopy(of: p)
        for (at, old) in [(ref, p)] + (twin.map { [$0] } ?? []) {
            var new = old
            if v.lat != old.lat || v.lon != old.lon {
                new.lat = v.lat
                new.lon = v.lon
                new.flags.insert(.coordinateChanged)
            }
            if !Self.same(v.elevation, p.elevation) {
                new.elevation = v.elevation
                new.flags.insert(.elevationChanged)
            }
            if !Self.same(v.time, p.time) {
                new.time = v.time
                new.flags.insert(.timeChanged)
                new.flags.remove(.timeEstimated)
            }
            if v.name != document.name(of: p) {
                // A linked stop's name lives on its waypoint; the track point only gets one if it had one.
                if at != ref || twin == nil || document.names[old.id] != nil {
                    new.flags.insert(.nameChanged)
                    changes.append(.name(old.id, old: document.names[old.id], new: v.name))
                }
            }
            if new != old { changes.append(.set(at, old: old, new: new)) }
        }
        return commit(label, changes)
    }

    /// Adds a point so that it ends up at `index`. Between two points its time and elevation are worked out
    /// from how far along it sits; at either end of the line they're left empty.
    @discardableResult
    mutating func insert(list l: Int, at index: Int, lat: Double, lon: Double, name: String? = nil) -> PointRef? {
        guard document.lists.indices.contains(l), (0...document.lists[l].points.count).contains(index) else { return nil }
        let points = document.lists[l].points
        let before = index > 0 ? points[index - 1] : nil
        let after = index < points.count ? points[index] : nil
        var new = GPXPoint(id: document.nextID, lat: lat, lon: lon)
        document.nextID += 1
        if let before, let after, document.lists[l].isLine {
            let d0 = Geo.distance(before.lat, before.lon, lat, lon)
            let d1 = Geo.distance(lat, lon, after.lat, after.lon)
            let f = d0 + d1 > 0 ? d0 / (d0 + d1) : 0.5
            new.elevation = before.elevation + (after.elevation - before.elevation) * f
            new.time = before.time + (after.time - before.time) * f
            if !new.time.isNaN {
                new.time = (new.time * 1000).rounded() / 1000
                new.flags.insert(.timeEstimated)
            }
        }
        var changes: [Change] = []
        var named = new.id
        // If a neighbour is stored as a waypoint too, the new stop is as well.
        if document.lists[l].isLine,
           let (at, offset) = before.flatMap({ linkedCopy(of: $0) }).map({ ($0.0, 1) })
            ?? after.flatMap({ linkedCopy(of: $0) }).map({ ($0.0, 0) }) {
            var copy = new
            copy.id = document.nextID
            document.nextID += 1
            copy.flags.insert(.linkedCopy)
            // As in `update`: a linked stop's name lives on its waypoint.
            named = copy.id
            document.links[new.id] = copy.id
            document.links[copy.id] = new.id
            changes.append(.insert(list: at.list, indices: [at.index + offset], points: [copy]))
        }
        changes.append(.insert(list: l, indices: [index], points: [new]))
        if let name { changes.append(.name(named, old: nil, new: name)) }
        commit("Add Point", changes)
        return PointRef(list: l, index: index)
    }

    /// Replaces everything between two points of a line with `path`. Undone together with the edit that led to it, if that
    /// was the last one: `revision` as it was right after.
    @discardableResult
    mutating func setPath(from a: UInt32, to b: UInt32, _ path: [(lat: Double, lon: Double)], after edit: Int) -> Path.Change? {
        guard let (l, from, to) = document.stretch(a, b) else { return nil }
        let start = document.lists[l].points[from], end = document.lists[l].points[to]
        var along: [Double] = [], sum = 0.0, last = (lat: start.lat, lon: start.lon)
        for c in path + [(end.lat, end.lon)] {
            sum += Geo.distance(last.lat, last.lon, c.lat, c.lon)
            along.append(sum)
            last = c
        }
        let first = document.nextID
        var new: [GPXPoint] = []
        for (i, c) in path.enumerated() {
            var p = GPXPoint(id: document.nextID, lat: c.lat, lon: c.lon)
            document.nextID += 1
            let f = sum > 0 ? along[i] / sum : 0
            p.elevation = start.elevation + (end.elevation - start.elevation) * f
            p.time = start.time + (end.time - start.time) * f
            if !p.time.isNaN {
                p.time = (p.time * 1000).rounded() / 1000
                p.flags.insert(.timeEstimated)
            }
            new.append(p)
        }
        var changes: [Change] = []
        let old = Array(from + 1..<to)
        if !old.isEmpty { changes.append(.remove(list: l, indices: old, points: old.map { document.lists[l].points[$0] })) }
        if !new.isEmpty { changes.append(.insert(list: l, indices: Array(from + 1...from + new.count), points: new)) }
        let joins = revision == edit && !undoStack.isEmpty
        commit("Follow Road", changes)
        if joins, !changes.isEmpty {
            undoStack.removeLast()
            undoStack[undoStack.count - 1].changes += changes
        }
        return Path.Change(list: l, from: from, to: to, ids: first..<document.nextID)
    }

    /// Deletes points, given as ascending indices per list, along with their linked waypoints.
    @discardableResult
    mutating func delete(_ selection: [Int: [Int]]) -> Set<Int> {
        var doomed = selection.mapValues { IndexSet($0) }
        var copies = Set<UInt32>()
        for (l, indices) in selection {
            for i in indices { if let c = document.links[document.lists[l].points[i].id] { copies.insert(c) } }
        }
        if !copies.isEmpty {
            for l in document.lists.indices {
                for (i, p) in document.lists[l].points.enumerated() where copies.contains(p.id) {
                    doomed[l, default: IndexSet()].insert(i)
                }
            }
        }
        let changes: [Change] = doomed.sorted { $0.key < $1.key }.compactMap { l, set in
            set.isEmpty ? nil : .remove(list: l, indices: Array(set), points: set.map { document.lists[l].points[$0] })
        }
        let count = selection.values.reduce(0) { $0 + $1.count }
        return commit(count == 1 ? "Delete Point" : "Delete \(count) Points", changes)
    }

    // MARK: Undo

    var undoLabel: String? { undoStack.last?.label }
    var redoLabel: String? { redoStack.last?.label }

    @discardableResult
    mutating func undo() -> Set<Int> {
        guard let edit = undoStack.popLast() else { return [] }
        let inverse = edit.changes.reversed().map(Self.inverse)
        inverse.forEach { apply($0) }
        redoStack.append(edit)
        revision += 1
        return touched(inverse)
    }

    @discardableResult
    mutating func redo() -> Set<Int> {
        guard let edit = redoStack.popLast() else { return [] }
        edit.changes.forEach { apply($0) }
        undoStack.append(edit)
        revision += 1
        return touched(edit.changes)
    }

    /// Restores the "estimated" marks after an autosaved file is opened again.
    mutating func markEstimated(_ refs: [PointRef]) {
        for r in refs where self[r] != nil { document.lists[r.list].points[r.index].flags.insert(.timeEstimated) }
    }

    // MARK: Inside

    /// The waypoint (or track point) that repeats this point, wherever it is now.
    func linkedCopy(of p: GPXPoint) -> (PointRef, GPXPoint)? {
        guard let id = document.links[p.id] else { return nil }
        for l in document.lists.indices {
            if let i = document.lists[l].points.firstIndex(where: { $0.id == id }) {
                return (PointRef(list: l, index: i), document.lists[l].points[i])
            }
        }
        return nil
    }

    @discardableResult
    private mutating func commit(_ label: String, _ changes: [Change]) -> Set<Int> {
        guard !changes.isEmpty else { return [] }
        changes.forEach { apply($0) }
        undoStack.append(Edit(label: label, changes: changes))
        redoStack.removeAll()
        revision += 1
        return touched(changes)
    }

    private func touched(_ changes: [Change]) -> Set<Int> {
        var s = Set<Int>()
        for c in changes {
            switch c {
            case .set(let r, _, _): s.insert(r.list)
            case .insert(let l, _, _), .remove(let l, _, _): s.insert(l)
            case .name: break
            }
        }
        return s
    }

    private static func inverse(_ c: Change) -> Change {
        switch c {
        case .set(let r, let old, let new): .set(r, old: new, new: old)
        case .insert(let l, let i, let p): .remove(list: l, indices: i, points: p)
        case .remove(let l, let i, let p): .insert(list: l, indices: i, points: p)
        case .name(let id, let old, let new): .name(id, old: new, new: old)
        }
    }

    private mutating func apply(_ c: Change) {
        switch c {
        case .set(let r, _, let new):
            document.lists[r.list].points[r.index] = new
        case .name(let id, _, let new):
            document.names[id] = new
        case .insert(let l, let indices, let points):
            if indices.count == 1 {
                document.lists[l].points.insert(points[0], at: indices[0])
                return
            }
            // One pass, however many points come back.
            let old = document.lists[l].points
            var merged: [GPXPoint] = []
            merged.reserveCapacity(old.count + points.count)
            var from = 0
            for (k, index) in indices.enumerated() {
                let take = index - merged.count
                merged.append(contentsOf: old[from..<from + take])
                from += take
                merged.append(points[k])
            }
            merged.append(contentsOf: old[from...])
            document.lists[l].points = merged
        case .remove(let l, let indices, _):
            let old = document.lists[l].points
            var kept: [GPXPoint] = []
            kept.reserveCapacity(old.count - indices.count)
            var from = 0
            for index in indices {
                kept.append(contentsOf: old[from..<index])
                from = index + 1
            }
            kept.append(contentsOf: old[from...])
            document.lists[l].points = kept
        }
    }

    private static func same(_ a: Double, _ b: Double) -> Bool { a == b || (a.isNaN && b.isNaN) }
}
