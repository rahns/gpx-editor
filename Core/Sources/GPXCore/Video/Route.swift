import Foundation

/// What the person chose for this file in particular, as opposed to the look of the video.
struct RouteChoices: Equatable, Sendable {
    struct Leg: Equatable, Sendable {
        /// Nil follows the general choice.
        var model: ModelKind?
        /// How long it takes in the video. Nil gives it a share of the travel time.
        var seconds: Double?
        /// On top of the general zoom: 2 is twice as close.
        var zoom = 1.0
    }
    enum StopMark: String, CaseIterable, Sendable { case pin, dot, nothing }

    /// Lists left out, by position in the document.
    var hiddenLists: Set<Int> = []
    /// By the id of the leg's first point, so they survive edits elsewhere.
    var legs: [UInt32: Leg] = [:]
    /// Named stops that don't follow the general choice of pin, by point id.
    var marks: [UInt32: StopMark] = [:]
    /// Names given by hand for the video, by point id.
    var names: [UInt32: String] = [:]
    /// Stretches with a model of their own.
    var ownModels: Int { legs.values.filter { $0.model != nil }.count }

    /// Makes every stretch follow the general model again, keeping its time and zoom.
    mutating func clearModels() {
        for id in legs.keys { legs[id]?.model = nil }
        legs = legs.filter { $0.value != Leg() }
    }

    /// Countries that don't count, by name.
    var hiddenCountries: Set<String> = []
    /// Countries that count although no point says so, by name.
    var addedCountries: Set<String> = []
    /// The part of the route shown, as fractions of its points.
    var from = 0.0
    var to = 1.0
}

extension RouteChoices {
    /// For keeping between launches. Point ids change when a file is read again, so points are known by place and time.
    struct Saved: Codable {
        struct Leg: Codable { var point: String, model: String?, seconds: Double?, zoom: Double }
        var file: String
        var hidden: [Int]
        var legs: [Leg]
        var marks: [String: String]
        var names: [String: String]?
        var countries: [String]?
        var added: [String]?
        var from: Double
        var to: Double
    }

    private static func key(_ p: GPXPoint) -> String { "\(p.lat) \(p.lon) \(p.time.isNaN ? 0 : p.time)" }

    func saved(_ d: GPXDocument?, file: String) -> Saved {
        var keys: [UInt32: String] = [:]
        for l in d?.lists ?? [] { for p in l.points where legs[p.id] != nil || marks[p.id] != nil || names[p.id] != nil { keys[p.id] = Self.key(p) } }
        return Saved(file: file, hidden: hiddenLists.sorted(), legs: legs.compactMap { id, l in
            keys[id].map { Saved.Leg(point: $0, model: l.model?.rawValue, seconds: l.seconds, zoom: l.zoom) }
        }, marks: Dictionary(marks.compactMap { id, m in keys[id].map { ($0, m.rawValue) } }, uniquingKeysWith: { a, _ in a }),
        names: Dictionary(names.compactMap { id, n in keys[id].map { ($0, n) } }, uniquingKeysWith: { a, _ in a }), countries: hiddenCountries.sorted(), added: addedCountries.sorted(), from: from, to: to)
    }

    init(_ s: Saved, _ d: GPXDocument) {
        self.init()
        hiddenLists = Set(s.hidden.filter { d.lists.indices.contains($0) })
        hiddenCountries = Set(s.countries ?? [])
        addedCountries = Set(s.added ?? [])
        from = min(max(s.from, 0), 1)
        to = min(max(s.to, from), 1)
        let legs = Dictionary(s.legs.map { ($0.point, $0) }, uniquingKeysWith: { a, _ in a })
        let given = s.names ?? [:]
        guard !legs.isEmpty || !s.marks.isEmpty || !given.isEmpty else { return }
        // Waypoints that only repeat a point have the same place and time.
        for l in d.lists { for p in l.points where !p.flags.contains(.linkedCopy) {
            let k = Self.key(p)
            if let g = legs[k] { self.legs[p.id] = Leg(model: g.model.flatMap(ModelKind.init), seconds: g.seconds, zoom: g.zoom) }
            if let m = s.marks[k].flatMap(StopMark.init) { marks[p.id] = m }
            if let n = given[k] { names[p.id] = n }
        } }
    }
}

struct RoutePoint: Sendable {
    var id: UInt32
    /// Map points. Runs on past the edge of the world where the route crosses the date line.
    var x, y: Double
    var lat, lon: Double
    var elevation: Double
    var time: Double
    var name: String?
    /// The name without the one given by hand.
    var fileName: String?
    /// Metres from the start.
    var distance = 0.0
}

/// A stretch travelled in one go, with one kind of transport.
struct RouteLeg: Identifiable, Sendable {
    /// The id of its first point.
    let id: UInt32
    let start: Int
    let end: Int
    /// Joins the end of one track to the start of the next; nothing was recorded there.
    let isGap: Bool
    let metres: Double
    /// Seconds, NaN when unknown.
    let seconds: Double
    let suggested: ModelKind
    var title = ""
}

/// The chosen lines of a file as one journey.
struct Route: Sendable {
    private(set) var points: [RoutePoint] = []
    private(set) var legs: [RouteLeg] = []
    /// Points with a name, in order.
    private(set) var stops: [Int] = []
    private(set) var hasTimes = false
    private(set) var hasElevations = false
    private(set) var climb = 0.0
    private(set) var title = ""

    var metres: Double { points.last?.distance ?? 0 }

    /// Lists that can be travelled: the lines, or the waypoints of a file that has nothing else.
    static func usableLists(_ d: GPXDocument) -> [Int] {
        let lines = d.lists.indices.filter { d.lists[$0].isLine && d.lists[$0].points.count > 1 }
        return lines.isEmpty ? d.lists.indices.filter { d.lists[$0].points.count > 1 } : lines
    }

    init?(_ d: GPXDocument, _ choices: RouteChoices = RouteChoices()) {
        let all = Self.usableLists(d)
        // A planned route next to the recorded track would repeat the journey, so it's only used on its own.
        let used = all.filter { !choices.hiddenLists.contains($0) }
        guard !used.isEmpty else { return nil }

        var starts: [Int] = []
        for l in used {
            starts.append(points.count)
            for p in d.lists[l].points {
                var (x, y) = Geo.project(p.lat, p.lon)
                if let last = points.last { x += Geo.world * ((last.x - x) / Geo.world).rounded() }
                points.append(RoutePoint(id: p.id, x: x, y: y, lat: p.lat, lon: p.lon, elevation: p.elevation, time: p.time, name: d.name(of: p)))
            }
        }
        if d.lists[used[0]].isLine { nameFromWaypoints(d, used) }
        for i in points.indices {
            points[i].fileName = points[i].name
            if let own = choices.names[points[i].id] { points[i].name = own }
        }

        // Trim, keeping at least two points.
        let n = points.count
        let from = min(max(Int((choices.from * Double(n - 1)).rounded()), 0), n - 2)
        let to = min(max(Int((choices.to * Double(n - 1)).rounded()), from + 1), n - 1)
        points = Array(points[from...to])
        starts = starts.map { $0 - from }.filter { $0 > 0 && $0 < points.count }

        for i in 1..<points.count {
            points[i].distance = points[i - 1].distance
                + Geo.distance(points[i - 1].lat, points[i - 1].lon, points[i].lat, points[i].lon)
        }
        checkTimes()
        fillElevations()
        stops = points.indices.filter { points[$0].name != nil }
        makeLegs(starts: Set(starts))
        title = d.lists[used[0]].title
    }

    /// Waypoints in many files mark places along the track, and carry the names people gave them; the track point that
    /// belongs to each takes its name. That's the one at the same moment, or else the nearest that isn't taken yet.
    private mutating func nameFromWaypoints(_ d: GPXDocument, _ used: [Int]) {
        let marks = d.lists.filter { !$0.isLine }.flatMap(\.points).filter { !$0.flags.contains(.linkedCopy) && d.names[$0.id] != nil }
        guard !marks.isEmpty else { return }
        var offset = 0
        var shapes: [(ListGeometry, Int)] = []
        for l in used {
            shapes.append((ListGeometry(d.lists[l]), offset))
            offset += d.lists[l].points.count
        }
        var moments: [Int: Int] = [:]
        if marks.contains(where: { !$0.time.isNaN }) {
            for (i, p) in points.enumerated() where !p.time.isNaN && moments[Int(p.time.rounded())] == nil { moments[Int(p.time.rounded())] = i }
        }
        // Some have the name of a waypoint that repeats them already.
        var taken = Set(points.indices.filter { d.links[points[$0].id].map { d.names[$0] != nil } ?? false })
        func away(_ i: Int, _ w: GPXPoint) -> Double { Geo.distance(points[i].lat, points[i].lon, w.lat, w.lon) }
        for w in marks.prefix(2000) {
            var found: Int?
            if !w.time.isNaN, let i = moments[Int(w.time.rounded())], !taken.contains(i), away(i, w) < 1000 { found = i }
            if found == nil {
                let (x, y) = Geo.project(w.lat, w.lon)
                let reach = 1000 * Geo.mapPointsPerMetre(w.lat)
                var best: (Int, Double)?
                for (g, offset) in shapes {
                    if let hit = g.nearestPoint(x, y, within: best?.1 ?? reach) { best = (hit.index + offset, hit.distance) }
                }
                found = best?.0
                // Somewhere visited twice: the other visit is the second waypoint's.
                if let i = found, taken.contains(i), points.count <= 5000 { found = points.indices.first { !taken.contains($0) && away($0, w) < 30 } }
            }
            guard let i = found, !taken.contains(i) else { continue }
            // A track point's own name only makes way for a waypoint in the very same place.
            if points[i].name == nil || away(i, w) < 30 { points[i].name = d.names[w.id]; taken.insert(i) }
        }
    }

    private mutating func checkTimes() {
        let known = points.lazy.filter { !$0.time.isNaN }.count
        guard known > 1, known * 10 >= points.count * 9, !points[0].time.isNaN, !points[points.count - 1].time.isNaN else { return }
        var last = points[0].time
        var backwards = 0
        for i in points.indices {
            if points[i].time.isNaN {
                // Halfway-house: the time of the nearest known neighbour is close enough where few are missing.
                points[i].time = last
            } else if points[i].time < last {
                backwards += 1
                points[i].time = last
            }
            last = points[i].time
        }
        hasTimes = backwards * 20 <= points.count && last > points[0].time
    }

    private mutating func fillElevations() {
        let known = points.indices.filter { !points[$0].elevation.isNaN }
        guard known.count > 1, known.count * 2 >= points.count else { return }
        hasElevations = true
        var k = 0
        for i in points.indices where points[i].elevation.isNaN {
            while k + 1 < known.count, known[k + 1] < i { k += 1 }
            let a = known[k], b = known[min(k + 1, known.count - 1)]
            let f = b > a ? clamp((points[i].distance - points[a].distance) / max(points[b].distance - points[a].distance, 1e-9), 0, 1) : 0
            points[i].elevation = mix(points[a].elevation, points[b].elevation, i < a ? 0 : f)
        }
        // Only climbs of a few metres count, or the jitter of a GPS would add up to a mountain.
        var low = points[0].elevation
        for p in points {
            if p.elevation > low + 4 { climb += p.elevation - low; low = p.elevation } else { low = min(low, p.elevation) }
        }
    }

    private mutating func makeLegs(starts: Set<Int>) {
        let n = points.count
        let hops = (1..<n).map { points[$0].distance - points[$0 - 1].distance }
        let median = hops.sorted()[hops.count / 2]
        // Trips are a handful of places far apart; recordings are thousands of points close together.
        let sparse = median > 2000 || (n < 60 && metres / Double(n) > 1500)
        var cuts: Set<Int> = [0, n - 1]
        var gaps: Set<Int> = []
        for s in stops { cuts.insert(s) }
        for s in starts where hops[s - 1] > max(200, median * 10) || sparse {
            cuts.insert(s - 1)
            cuts.insert(s)
            if !sparse { gaps.insert(s - 1) }
        }
        for (i, h) in hops.enumerated() where h > 50_000 && h > median * 20 {
            cuts.insert(i)
            cuts.insert(i + 1)
        }
        // Without names, each hop of a short trip is its own leg.
        if sparse, stops.count < 2, n <= 200 { cuts.formUnion(0..<n) }
        let order = cuts.sorted()
        var stopNumber = 0
        for (a, b) in zip(order, order.dropFirst()) {
            let metres = points[b].distance - points[a].distance
            let seconds = hasTimes ? points[b].time - points[a].time : .nan
            stopNumber += 1
            var leg = RouteLeg(id: points[a].id, start: a, end: b, isGap: gaps.contains(a) && b == a + 1,
                               metres: metres, seconds: seconds, suggested: suggest(a, b, metres, sparse: sparse || b == a + 1))
            let from = points[a].name, to = points[b].name
            leg.title = switch (from, to) {
            case let (f?, t?): "\(f) → \(t)"
            case let (nil, t?): "To \(t)"
            case let (f?, nil): "From \(f)"
            default: leg.isGap ? "Gap between tracks" : "Leg \(stopNumber)"
            }
            legs.append(leg)
        }
    }

    private func suggest(_ a: Int, _ b: Int, _ metres: Double, sparse: Bool) -> ModelKind {
        if sparse {
            let longest = (a + 1...b).map { points[$0].distance - points[$0 - 1].distance }.max() ?? 0
            return longest > 400_000 ? .plane : metres > 3000 ? .car : .walker
        }
        guard hasTimes else { return metres > 60_000 ? .car : .walker }
        // Moving speed: standing still doesn't count.
        var moved = 0.0, time = 0.0
        for i in a + 1...b {
            let d = points[i].distance - points[i - 1].distance, t = points[i].time - points[i - 1].time
            if t > 0, d / t > 0.5 { moved += d; time += t }
        }
        guard time > 0 else { return .walker }
        switch moved / time * 3.6 {
        case ..<6.8: return .walker
        case ..<13.5: return .runner
        case ..<42: return .bike
        case ..<170: return .car
        case ..<330: return .train
        default: return .plane
        }
    }
}

extension Geo {
    static func mapPointsPerMetre(_ lat: Double) -> Double {
        world / (40_075_016.686 * max(cos(lat * .pi / 180), 0.02))
    }

    /// A place part of the way along the shortest line between two others.
    static func between(_ a: (lat: Double, lon: Double), _ b: (lat: Double, lon: Double), _ f: Double) -> (lat: Double, lon: Double) {
        let r = Double.pi / 180
        func vector(_ p: (lat: Double, lon: Double)) -> V3 { V3(cos(p.lat * r) * cos(p.lon * r), cos(p.lat * r) * sin(p.lon * r), sin(p.lat * r)) }
        let u = vector(a), v = vector(b)
        let angle = acos(clamp(dot(u, v), -1, 1))
        // Exact opposites have no single shortest way.
        guard angle > 1e-9, angle < .pi - 1e-6 else { return (mix(a.lat, b.lat, f), mix(a.lon, b.lon, f)) }
        let p = (u * sin((1 - f) * angle) + v * sin(f * angle)) / sin(angle)
        return (asin(clamp(p.z, -1, 1)) / r, atan2(p.y, p.x) / r)
    }
}
