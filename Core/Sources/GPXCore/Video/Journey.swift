import Foundation

/// The shape of every country, as triangles small enough to lie on a ball. From Natural Earth (public domain).
struct CountryMap: Sendable {
    struct Country: Sendable {
        let name: String
        /// Two letters, or empty.
        let code: String
        let continent: String
        let points: [SIMD2<Double>]
        /// Three at a time, into `points`.
        let corners: [UInt32]
        let box: Box

        var flag: String {
            guard code.count == 2 else { return "" }
            return String(String.UnicodeScalarView(code.unicodeScalars.compactMap { Unicode.Scalar(0x1F1E6 + $0.value - 65) }))
        }

        func contains(_ p: SIMD2<Double>) -> Bool {
            guard box.contains(p.x, p.y) else { return false }
            func side(_ a: SIMD2<Double>, _ b: SIMD2<Double>) -> Double { (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) }
            for k in stride(from: 0, to: corners.count, by: 3) {
                let a = points[Int(corners[k])], b = points[Int(corners[k + 1])], c = points[Int(corners[k + 2])]
                if min(a.x, min(b.x, c.x)) > p.x || max(a.x, max(b.x, c.x)) < p.x || min(a.y, min(b.y, c.y)) > p.y || max(a.y, max(b.y, c.y)) < p.y { continue }
                let u = side(a, b), v = side(b, c), w = side(c, a)
                if (u >= 0 && v >= 0 && w >= 0) || (u <= 0 && v <= 0 && w <= 0) { return true }
            }
            return false
        }
    }
    let countries: [Country]

    static let none = CountryMap(countries: [])
    private init(countries: [Country]) { self.countries = countries }

    init?(_ data: Data) {
        let b = [UInt8](data)
        guard b.count > 8, b.starts(with: Array("CTR1".utf8)) else { return nil }
        var i = 4
        let unit = Geo.world / Double(1 << 20)
        func text() -> String? {
            guard i < b.count, i + 1 + Int(b[i]) <= b.count else { return nil }
            defer { i += 1 + Int(b[i]) }
            return String(decoding: b[(i + 1)..<(i + 1 + Int(b[i]))], as: UTF8.self)
        }
        func count() -> Int? {
            guard i + 4 <= b.count else { return nil }
            defer { i += 4 }
            return (0..<4).reduce(0) { $0 | Int(b[i + $1]) << (8 * $1) }
        }
        func step() -> Int? {
            var v = 0, shift = 0
            while i < b.count, shift < 40 {
                let c = Int(b[i])
                i += 1
                v |= (c & 127) << shift
                if c < 128 { return v & 1 == 1 ? -(v + 1) / 2 : v / 2 }
                shift += 7
            }
            return nil
        }
        var out: [Country] = []
        while i < b.count {
            guard let name = text(), let code = text(), let continent = text(), let n = count(), let t = count(), n < b.count, t < b.count else { return nil }
            var x = 0, y = 0, points: [SIMD2<Double>] = [], box = Box.empty
            points.reserveCapacity(n)
            for _ in 0..<n {
                guard let dx = step(), let dy = step() else { return nil }
                x += dx
                y += dy
                points.append(SIMD2(Double(x) * unit, Double(y) * unit))
                box.add(Double(x) * unit, Double(y) * unit)
            }
            var k = 0, corners: [UInt32] = []
            corners.reserveCapacity(t * 3)
            for _ in 0..<(t * 3) {
                guard let d = step() else { return nil }
                k += d
                guard points.indices.contains(k) else { return nil }
                corners.append(UInt32(k))
            }
            out.append(Country(name: name, code: code, continent: continent, points: points, corners: corners, box: box))
        }
        countries = out
    }

    /// `last` is tried first: journeys stay in a country for a while.
    func find(_ x: Double, _ y: Double, last: Int? = nil) -> Int? {
        let p = SIMD2(x - (x / Geo.world).rounded(.down) * Geo.world, y)
        if let last, countries[last].contains(p) { return last }
        return countries.indices.first { $0 != last && countries[$0].contains(p) }
    }
}

/// Which countries a route goes through, and where it crosses the sea.
struct Journey: Sendable {
    struct Visit: Sendable {
        /// Into the map's countries.
        let country: Int
        let name: String
        let flag: String
        let continent: String
        /// Metres from the start at the first border crossing.
        let entered: Double
    }
    /// Each country once, in order.
    private(set) var visits: [Visit] = []
    /// For each leg, whether it's mostly over water.
    private(set) var atSea: [Bool] = []

    static let none = Journey()
    private init() {}

    init(_ route: Route, _ map: CountryMap) {
        guard !map.countries.isEmpty else { return }
        let p = route.points
        // Places seen from the air don't count, only where a flight starts and lands.
        var flown = Set<Int>()
        for l in route.legs where l.suggested.flies && l.end - l.start > 1 { flown.formUnion((l.start + 1)..<l.end) }
        let step = max(1, p.count / 4000), stops = Set(route.stops)
        let samples = p.indices.filter { ($0 % step == 0 || $0 == p.count - 1 || stops.contains($0)) && !flown.contains($0) }

        var seen = Set<Int>(), now: Int?, since = 0
        for (k, i) in samples.enumerated() {
            let found = map.find(p[i].x, p[i].y, last: now)
            if found != now { now = found; since = k }
            guard let c = found, !seen.contains(c) else { continue }
            // A track along a border can wander over the rough outline; that isn't a visit.
            let long = p[i].distance - p[samples[since]].distance > 3000, last = k == samples.count - 1
            let far = !last && p[samples[k + 1]].distance - p[i].distance > 2000
            guard p[i].name != nil || long || last || far else { continue }
            seen.insert(c)
            // Between two places far apart, the border is somewhere on the way.
            let first = samples[since]
            var entered = p[first].distance
            if since > 0 {
                let a = p[samples[since - 1]], b = p[first]
                if b.distance - a.distance > 2000, let f = (1..<24).first(where: { f in
                    let u = Double(f) / 24
                    return map.countries[c].contains(SIMD2(Self.wrapped(a.x + (b.x - a.x) * u), a.y + (b.y - a.y) * u))
                }) { entered = a.distance + (b.distance - a.distance) * Double(f) / 24 }
            }
            let country = map.countries[c]
            visits.append(Visit(country: c, name: country.name, flag: country.flag, continent: country.continent, entered: entered))
        }

        var last: Int?
        atSea = route.legs.map { l in
            guard l.metres > 5000, route.legs.count <= 3000 else { return false }
            var wet = 0
            var j = l.start
            for f in 1...9 {
                let d = p[l.start].distance + l.metres * Double(f) / 10
                while j < l.end - 1, p[j + 1].distance < d { j += 1 }
                let a = p[j], b = p[j + 1], u = b.distance > a.distance ? (d - a.distance) / (b.distance - a.distance) : 0
                last = map.find(a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u, last: last)
                if last == nil { wet += 1 }
            }
            return wet >= 5
        }
    }

    private static func wrapped(_ x: Double) -> Double { x - (x / Geo.world).rounded(.down) * Geo.world }
}

/// One of the big numbers of a trip.
enum TripTotal: String, Codable, CaseIterable, Sendable {
    case distance, overland, days, countries, continents, stops, flights, aroundEarth, climb
}

extension Storyboard {
    /// Metres not flown.
    var overlandMetres: Double {
        route.legs.indices.reduce(0) { $0 + (models[$1].flies || route.legs[$1].isGap && !settings.joinGaps ? 0 : route.legs[$1].metres) }
    }

    var flights: Int { route.legs.indices.filter { models[$0].flies && (!route.legs[$0].isGap || settings.joinGaps) }.count }

    /// Counted in dates, as travellers do: the first day is day 1.
    func day(_ time: Double) -> Int {
        guard let a = route.points.first?.time, !time.isNaN else { return 1 }
        return max(1, Int(((time + utcOffset) / 86400).rounded(.down) - ((a + utcOffset) / 86400).rounded(.down)) + 1)
    }

    /// Nil where there's nothing worth telling.
    func total(_ t: TripTotal) -> (label: String, value: String)? {
        let metres = route.metres - skipped
        switch t {
        case .distance: return ("Distance", VideoText.distance(metres, miles: settings.miles))
        case .overland: return ("Overland", VideoText.distance(overlandMetres, miles: settings.miles))
        case .days:
            guard route.hasTimes, let a = route.points.first?.time, let b = route.points.last?.time else { return nil }
            let n = day(b)
            return n > 1 ? ("Days", VideoText.count(n)) : ("Time", VideoText.span(b - a))
        case .countries: return visits.count > 1 ? ("Countries", "\(visits.count)") : nil
        case .continents:
            let n = Set(visits.map(\.visit.continent)).count
            return n > 1 ? ("Continents", "\(n)") : nil
        case .stops: return route.stops.count > 2 ? ("Stops", VideoText.count(route.stops.count)) : nil
        case .flights: return (flights == 1 ? "Flight" : "Flights", "\(flights)")
        case .aroundEarth:
            let f = metres / 40_075_017
            guard f >= 0.05 else { return nil }
            return ("Around the Earth", f < 1 ? "\(Int((f * 100).rounded())) %" : String(format: "%.1f×", f))
        case .climb: return route.hasElevations && route.climb >= 10 ? ("Climb", VideoText.height(route.climb, miles: settings.miles)) : nil
        }
    }

    /// Something to post along with the video.
    var caption: String {
        var lines: [String] = []
        if !settings.title.isEmpty { lines += [settings.title, ""] }
        func value(_ t: TripTotal) -> String? { total(t)?.value }
        var facts: [String] = []
        if let d = total(.days), d.label == "Days" { facts.append("\(d.value) days") }
        if let c = value(.countries) { facts.append("\(c) countries") }
        if let c = value(.continents) { facts.append("\(c) continents") }
        let none = flights == 0 && route.metres > 300_000
        facts.append((value(.distance) ?? "") + (none ? " overland" : ""))
        if none { facts.append("0 flights") }
        lines.append(facts.joined(separator: " · "))
        if let f = total(.aroundEarth), route.metres >= 20_000_000 {
            lines.append(route.metres >= 40_075_017 ? "That's \(f.value) around the Earth 🌍" : "That's \(f.value) of the way around the Earth 🌍")
        }
        let flags = visits.map(\.visit.flag).filter { !$0.isEmpty }
        if flags.count > 1 { lines += ["", flags.joined(separator: " ")] }
        return lines.joined(separator: "\n")
    }
}
