import Foundation

/// The route and settings turned into a film: where the traveller and the camera are at every moment.
struct Storyboard: Sendable {
    /// Moments are worked out this many times a second, and blended in between.
    static let rate = 30.0

    /// One corner of the drawn line.
    struct Vertex: Sendable {
        var x, y: Double
        /// Metres above the ground, on flights.
        var lift: Double
        /// Metres from the start of the route.
        var distance: Double
        var leg: Int
        var color: SIMD3<Float>
    }

    struct Pin: Sendable {
        let x, y: Double
        let distance: Double
        /// Seconds into the video.
        let time: Double
        let name: String?
        let detail: String?
        let number: Int
        /// Nil shows no pin, only the name.
        var style: VideoSettings.PinStyle?
    }

    struct Place: Sendable {
        var x, y, lift: Double
        var leg: Int
        var elevation: Double
        var time: Double
        /// Metres a second, NaN when unknown.
        var speed: Double
    }

    let route: Route
    let settings: VideoSettings
    let models: [ModelKind]
    private(set) var vertices: [Vertex] = []
    private(set) var pins: [Pin] = []
    /// Elevation along the way, evenly spaced, for the little chart.
    private(set) var profile: [Double] = []
    /// Metres travelled at each moment; the parts skipped between tracks aren't counted.
    private(set) var travelled: [Double] = []
    private(set) var legAt: [Int] = []
    private(set) var cameras: [CameraState] = []
    private(set) var headings: [Double] = []
    private(set) var leans: [Double] = []
    /// Drives wheels and legs: grows while moving.
    private(set) var phases: [Double] = []
    private(set) var legStarts: [Double] = []
    /// Seconds each leg takes on screen.
    private(set) var legTimes: [Double] = []
    let duration: Double
    private(set) var travelEnd = 0.0
    private(set) var utcOffset = 0.0
    private(set) var skipped = 0.0
    /// Recorded time was asked for, but the file has none that can be used.
    let timesMissing: Bool

    /// The video in pieces, cut in the middle of each stop, for putting photos in between.
    var clips: [(title: String, from: Double, to: Double)] {
        var out: [(title: String, from: Double, to: Double)] = []
        var from = 0.0, first: String?
        for (i, leg) in route.legs.enumerated() where legTimes[i] > 0 || i == route.legs.count - 1 {
            let last = i == route.legs.count - 1
            if first == nil { first = route.points[leg.start].name }
            let arrive = legStarts[i] + legTimes[i]
            let next = last ? duration : legStarts[i + 1]
            let cut = last ? duration : (arrive + next) / 2
            // Pieces too short to see go with the next one.
            guard last || (route.points[leg.end].name != nil && cut - from >= 1) else { continue }
            let names = [first, route.points[leg.end].name].compactMap { $0 }
            out.append((names.isEmpty ? "Part \(out.count + 1)" : names.joined(separator: " – "), from, cut))
            from = cut
            first = nil
        }
        return out
    }

    var frameCount: Int { max(1, Int((duration * Double(settings.fps)).rounded())) }

    struct Entry: Sendable {
        let visit: Journey.Visit
        let time: Double
        let number: Int
    }
    /// The countries, and when in the video they're entered.
    private(set) var visits: [Entry] = []

    /// `heights` are for a file without elevations: metres above sea level at `heightPlaces`.
    init(_ route: Route, _ choices: RouteChoices, _ s: VideoSettings, _ journey: Journey = .none, heights: [Double]? = nil) {
        self.route = route
        settings = s
        models = route.legs.enumerated().map { i, leg in
            if let own = choices.legs[leg.id]?.model { return own }
            guard s.automaticModel else { return s.model }
            // Where there are no roads, it was a boat, unless it went as fast as a plane.
            if journey.atSea.indices.contains(i), journey.atSea[i], s.overland || !leg.suggested.flies { return .ship }
            if s.overland, leg.suggested.flies { return leg.metres > 800_000 ? .train : .bus }
            return leg.suggested
        }
        timesMissing = s.timing == .recorded && !route.hasTimes
        utcOffset = (route.points[0].lon / 15).rounded() * 3600

        // How long everything takes.
        legTimes = Self.legTimes(route, s, choices)
        var holds = route.legs.map { leg in route.points[leg.end].name != nil && !leg.isGap ? max(0, s.stopHold) : 0 }
        if !holds.isEmpty { holds[holds.count - 1] = 0 }
        let intro = max(0, s.intro), outro = max(0, s.outro)
        let travel = legTimes.reduce(0, +) + holds.reduce(0, +)
        duration = max(0.5, intro + travel + outro)
        travelEnd = intro + travel

        makeVertices()

        // Metres travelled at every moment.
        let count = Int((duration * Self.rate).rounded(.up)) + 2
        travelled = [Double](repeating: 0, count: count)
        legAt = [Int](repeating: 0, count: count)
        var start = intro, leg = 0
        legStarts = [intro]
        let pace = route.legs.indices.map { Pace(route, route.legs[$0], recorded: s.timing == .recorded && route.hasTimes) }
        for i in 0..<count {
            let t = Double(i) / Self.rate
            while leg < route.legs.count - 1, t >= start + legTimes[leg] + holds[leg] {
                start += legTimes[leg] + holds[leg]
                leg += 1
                legStarts.append(start)
            }
            let l = route.legs[leg]
            let u = legTimes[leg] > 0 ? clamp((t - start) / legTimes[leg], 0, 1) : (t >= start ? 1 : 0)
            // Slow down for stops, and at the very start and end; otherwise run straight through.
            let softStart = leg == 0 || holds[leg - 1] > 0, softEnd = leg == route.legs.count - 1 || holds[leg] > 0
            travelled[i] = route.points[l.start].distance + pace[leg].metres(at: Self.ease(u, legTimes[leg], softStart, softEnd))
            legAt[i] = leg
        }
        phases = [0]
        for i in 1..<count {
            let part = legTimes[legAt[i]] * route.metres > 0 ? route.legs[legAt[i]].metres / legTimes[legAt[i]] / Self.rate : 0
            let pace = part > 0 ? min((travelled[i] - travelled[i - 1]) / part, 1.6) : 0
            phases.append(phases[i - 1] + 9 / Self.rate * (models[legAt[i]].flies ? 1.4 : max(pace, 0)))
        }
        if !s.joinGaps { skipped = route.legs.filter(\.isGap).reduce(0) { $0 + $1.metres } }

        makePins(intro, choices)
        var number = 0
        for v in journey.visits where !choices.hiddenCountries.contains(v.name) {
            number += 1
            visits.append(Entry(visit: v, time: v.entered <= 0 ? max(0, intro - 0.2) : arrival(v.entered), number: number))
        }
        if let heights, !route.hasElevations { profile = Self.softened(heights, 1) } else { makeProfile() }
        makeCameras(intro, choices)
    }

    // MARK: Time

    /// Shares the travel time out over the legs. Legs with a time of their own take that, on top of the rest.
    private static func legTimes(_ route: Route, _ s: VideoSettings, _ choices: RouteChoices) -> [Double] {
        let travelled = route.legs.indices.filter { !route.legs[$0].isGap || s.joinGaps }
        let own = travelled.compactMap { i in choices.legs[route.legs[i].id]?.seconds.map { (i, clamp($0, 0.2, 600)) } }
        let moving = travelled.filter { i in !own.contains { $0.0 == i } }
        // The others keep the time they'd have had, so setting one leg doesn't change the rest.
        let shares = share(route, s, travelled)
        var times = own.isEmpty ? shares : shares.indices.map { moving.contains($0) ? shares[$0] : 0 }
        for (i, seconds) in own { times[i] = seconds }
        return times
    }

    private static func share(_ route: Route, _ s: VideoSettings, _ moving: [Int]) -> [Double] {
        let total = clamp(s.travel, 1, 3600)
        var weights = [Double](repeating: 0, count: route.legs.count)
        for i in moving {
            let l = route.legs[i], metres = max(l.metres, 1)
            let w: Double
            switch s.timing {
            case .steady: w = metres
            case .balanced: w = pow(metres, 0.45)
            case .equalLegs: w = 1
            case .recorded: w = route.hasTimes ? max(Pace.activeTime(route, l), 1) : metres
            }
            weights[i] = w
        }
        // When balanced, no leg is so short that it can't be seen, unless there are too many to allow that. The same speed or the
        // recorded one wouldn't be that any more: many short legs in a row would crawl, and the rest rush to make up for it.
        let least = s.timing == .balanced ? min(0.4, total / Double(max(moving.count, 1)) * 0.25) : 0
        let sum = weights.reduce(0, +)
        guard sum > 0 else { return weights }
        var times = weights.map { $0 > 0 ? max($0 / sum * total, least) : 0 }
        for _ in 0..<4 {
            let fixed = times.filter { $0 > 0 && $0 <= least }.reduce(0, +)
            let free = times.filter { $0 > least }.reduce(0, +)
            guard free > 0 else { break }
            let f = (total - fixed) / free
            times = times.map { $0 > least ? max($0 * f, least) : $0 }
        }
        return times
    }

    /// Progress through a leg that speeds up and slows down over at most half a second at either end.
    private static func ease(_ u: Double, _ seconds: Double, _ start: Bool, _ end: Bool) -> Double {
        guard seconds > 0 else { return u }
        let r = min(0.7 / seconds, 0.4)
        let a = start ? r : 0, b = end ? r : 0
        // The area under a speed curve with sloped ends, scaled to 1.
        let top = 1 / (1 - a / 2 - b / 2)
        if u < a { return top * u * u / (2 * a) }
        if u > 1 - b { return 1 - top * (1 - u) * (1 - u) / (2 * b) }
        return top * (u - a / 2)
    }

    /// Turns a leg's progress in time into metres: evenly, or the way it was recorded.
    private struct Pace {
        private var times: [Double] = []
        private var metres: [Double] = []
        private let whole: Double

        init(_ route: Route, _ leg: RouteLeg, recorded: Bool) {
            whole = leg.metres
            guard recorded, leg.end > leg.start + 1 else { return }
            var t = 0.0
            times.append(0)
            metres.append(0)
            for i in leg.start + 1...leg.end {
                t += Self.active(route, i)
                times.append(t)
                metres.append(route.points[i].distance - route.points[leg.start].distance)
            }
            if t <= 0 { times = []; metres = [] }
        }

        /// Time spent getting to point `i`, without the time spent standing still.
        private static func active(_ route: Route, _ i: Int) -> Double {
            let d = route.points[i].distance - route.points[i - 1].distance, t = route.points[i].time - route.points[i - 1].time
            return t > 0 ? min(t, d / 0.3) : 0
        }

        static func activeTime(_ route: Route, _ leg: RouteLeg) -> Double {
            (leg.start + 1...leg.end).reduce(0) { $0 + active(route, $1) }
        }

        func metres(at u: Double) -> Double {
            guard let last = times.last else { return whole * u }
            let t = u * last
            let k = min(max(Storyboard.upper(times.count) { times[$0] > t }, 1), times.count - 1)
            let span = times[k] - times[k - 1]
            return span > 0 ? mix(metres[k - 1], metres[k], clamp((t - times[k - 1]) / span, 0, 1)) : metres[k]
        }
    }

    /// The first index where `after` holds, in an ordered run of `n`.
    static func upper(_ n: Int, _ after: (Int) -> Bool) -> Int {
        var lo = 0, hi = n
        while lo < hi {
            let mid = (lo + hi) / 2
            if after(mid) { hi = mid } else { lo = mid + 1 }
        }
        return lo
    }

    // MARK: The line

    private mutating func makeVertices() {
        let p = route.points
        var speeds: [Double] = []
        let coloring = settings.lineColoring
        let useSpeed = coloring == .speed && route.hasTimes, useHeight = coloring == .elevation && route.hasElevations
        if useSpeed { speeds = Self.softened(p.indices.map { i in
            guard i > 0, p[i].time > p[i - 1].time else { return 0 }
            return (p[i].distance - p[i - 1].distance) / (p[i].time - p[i - 1].time)
        }, 3) }
        let values = useSpeed ? speeds : useHeight ? p.map(\.elevation) : []
        // The outermost few percent are left out, so one bad reading doesn't flatten the colours.
        let sorted = values.sorted()
        let low = sorted.isEmpty ? 0 : sorted[sorted.count / 50], high = sorted.isEmpty ? 1 : sorted[sorted.count - 1 - sorted.count / 50]
        let solid = SIMD3<Float>(settings.lineColor.vector)
        func color(_ i: Int) -> SIMD3<Float> {
            values.isEmpty ? solid : Self.ramp(high > low ? clamp((values[i] - low) / (high - low), 0, 1) : 0.5)
        }

        vertices.reserveCapacity(p.count + 64)
        for (l, leg) in route.legs.enumerated() {
            for i in leg.start...leg.end {
                if i == leg.start, l > 0 {
                    // Each leg starts with its own copy of the shared point, so its colour and leg number are its own.
                    vertices.append(Vertex(x: vertices[vertices.count - 1].x, y: vertices[vertices.count - 1].y, lift: 0,
                                           distance: p[i].distance, leg: l, color: color(i)))
                    continue
                }
                guard i > leg.start else {
                    vertices.append(Vertex(x: p[i].x, y: p[i].y, lift: 0, distance: p[i].distance, leg: l, color: color(i)))
                    continue
                }
                let hop = p[i].distance - p[i - 1].distance
                if models[l].flies, settings.flightArcs, hop > 5000 {
                    // Along the globe's shortest line, rising and coming down again.
                    let n = 64
                    var x = vertices[vertices.count - 1].x
                    for k in 1..<n {
                        let f = Double(k) / Double(n)
                        let g = Geo.between((p[i - 1].lat, p[i - 1].lon), (p[i].lat, p[i].lon), f)
                        var (gx, gy) = Geo.project(g.lat, g.lon)
                        gx += Geo.world * ((x - gx) / Geo.world).rounded()
                        x = gx
                        vertices.append(Vertex(x: gx, y: gy, lift: min(hop, 3_000_000) * 0.11 * 4 * f * (1 - f),
                                               distance: mix(p[i - 1].distance, p[i].distance, f), leg: l, color: color(i)))
                    }
                }
                let last = vertices[vertices.count - 1].x
                let x = p[i].x + Geo.world * ((last - p[i].x) / Geo.world).rounded()
                vertices.append(Vertex(x: x, y: p[i].y, lift: 0, distance: p[i].distance, leg: l, color: color(i)))
            }
        }
    }

    /// Blue, green, yellow, red.
    static func ramp(_ f: Double) -> SIMD3<Float> {
        let stops: [SIMD3<Float>] = [SIMD3(0.16, 0.50, 0.95), SIMD3(0.18, 0.78, 0.48), SIMD3(0.98, 0.82, 0.16), SIMD3(0.93, 0.23, 0.16)]
        let v = Float(clamp(f, 0, 1)) * 3, k = min(Int(v), 2)
        return stops[k] + (stops[k + 1] - stops[k]) * (v - Float(k))
    }

    /// The place `metres` along the route, on the leg being travelled.
    func place(_ metres: Double, leg: Int) -> Place {
        // Where legs meet there are two vertices with the same distance; the leg settles which counts.
        let k = min(max(Self.upper(vertices.count) { vertices[$0].leg > leg || (vertices[$0].leg == leg && vertices[$0].distance > metres) }, 1), vertices.count - 1)
        let a = vertices[k - 1], b = vertices[k]
        let span = b.distance - a.distance
        let f = a.leg == b.leg && span > 0 ? clamp((metres - a.distance) / span, 0, 1) : 0
        let p = route.points
        let i = min(max(Self.upper(p.count) { p[$0].distance > metres }, 1), p.count - 1)
        let hop = p[i].distance - p[i - 1].distance
        let g = hop > 0 ? clamp((metres - p[i - 1].distance) / hop, 0, 1) : 0
        // Speed over a handful of points: from one to the next it jumps about.
        let lo = max(0, i - 4), hi = min(p.count - 1, i + 3)
        let seconds = p[hi].time - p[lo].time
        return Place(x: mix(a.x, b.x, f), y: mix(a.y, b.y, f), lift: mix(a.lift, b.lift, f), leg: leg,
                     elevation: mix(p[i - 1].elevation, p[i].elevation, g), time: mix(p[i - 1].time, p[i].time, g),
                     speed: route.hasTimes && seconds > 0 ? (p[hi].distance - p[lo].distance) / seconds : .nan)
    }

    private func moment(_ t: Double) -> (Int, Double) {
        let v = clamp(t * Self.rate, 0, Double(travelled.count - 1))
        let i = min(Int(v), travelled.count - 2)
        return (i, v - Double(i))
    }

    func metres(at t: Double) -> (metres: Double, leg: Int) {
        let (i, f) = moment(t)
        // A cut between tracks happens at once, not halfway between two moments.
        if legAt[i + 1] > legAt[i], !settings.joinGaps { return (travelled[i], legAt[i]) }
        let m = mix(travelled[i], travelled[i + 1], f)
        return (m, m > route.points[route.legs[legAt[i]].end].distance ? legAt[i + 1] : legAt[i])
    }

    func place(at t: Double) -> Place {
        let m = metres(at: t)
        return place(m.metres, leg: m.leg)
    }

    func camera(at t: Double) -> CameraState {
        let (i, f) = moment(t)
        return cameras[i].toward(cameras[i + 1], f)
    }

    func heading(at t: Double) -> Double {
        let (i, f) = moment(t)
        return mix(headings[i], headings[i + 1], f)
    }

    func lean(at t: Double) -> Double {
        let (i, f) = moment(t)
        return mix(leans[i], leans[i + 1], f)
    }

    func phase(at t: Double) -> Double {
        let (i, f) = moment(t)
        return mix(phases[i], phases[i + 1], f)
    }

    /// Where one kind of transport makes way for another, the first shrinks away and the next one grows.
    func modelScale(at t: Double) -> Double {
        var scale = smooth(t / 0.35)
        let k = Self.upper(legStarts.count) { legStarts[$0] > t }
        for i in [k - 1, k] where i > 0 && i < legStarts.count && models[i] != models[i - 1] {
            scale = min(scale, smooth(abs(t - legStarts[i]) / 0.2))
        }
        return scale
    }

    /// When the traveller first gets `metres` along.
    func arrival(_ metres: Double) -> Double {
        let k = Self.upper(travelled.count) { travelled[$0] >= metres - 0.001 }
        guard k > 0, k < travelled.count else { return k == 0 ? 0 : duration }
        let span = travelled[k] - travelled[k - 1]
        return (Double(k - 1) + (span > 0 ? (metres - travelled[k - 1]) / span : 1)) / Self.rate
    }

    // MARK: Pins

    private mutating func makePins(_ intro: Double, _ choices: RouteChoices) {
        let s = settings, p = route.points
        guard s.pins != .none || s.names != .never || !choices.marks.isEmpty else { return }
        var chosen: [(index: Int, name: String?)] = []
        switch s.pins {
        case .distance:
            let unit = s.miles ? 1609.344 : 1000.0
            let step = max(s.pinDistance, 0.1) * unit
            let n = min(Int(route.metres / step), 500)
            guard n > 0 else { return }
            for k in 1...n {
                let metres = Double(k) * step
                guard let leg = route.legs.firstIndex(where: { route.points[$0.end].distance >= metres }), !route.legs[leg].isGap else { continue }
                let at = place(metres, leg: leg)
                let label = NumberText.format(Double(k) * s.pinDistance, decimals: 1) + (s.miles ? " mi" : " km")
                pins.append(Pin(x: at.x, y: at.y, distance: metres, time: arrival(metres), name: label,
                                detail: detail(elevation: at.elevation, time: at.time, distance: nil), number: k, style: s.pinStyle))
            }
            return
        case .every:
            chosen = p.indices.map { ($0, p[$0].name) }
        case .named, .none:
            chosen = route.stops.map { ($0, p[$0].name) }
            if chosen.isEmpty { chosen = [(0, "Start"), (p.count - 1, "Finish")] }
        }
        var last = -Double.infinity
        for (k, c) in chosen.enumerated() {
            let q = p[c.index]
            let time = c.index == 0 ? max(0, intro - 0.3) : arrival(q.distance)
            // A recording has thousands of points: a few a second is all that can be seen.
            if s.pins == .every, q.name == nil, time - last < 0.12, c.index != 0, c.index != p.count - 1 { continue }
            last = time
            let leg = route.legs.firstIndex { c.index >= $0.start && c.index <= $0.end } ?? 0
            let at = place(q.distance, leg: leg)
            let name = c.name ?? (s.numberUnnamed ? "Point \(c.index + 1)" : nil)
            let style: VideoSettings.PinStyle? = switch choices.marks[q.id] {
            case .pin: s.pinStyle == .dot ? .pin : s.pinStyle
            case .dot: .dot
            case .nothing: nil
            case nil: s.pins == .none ? nil : s.pinStyle
            }
            pins.append(Pin(x: at.x, y: q.y, distance: q.distance, time: time, name: name,
                            detail: detail(elevation: q.elevation, time: q.time, distance: q.distance), number: s.pins == .every ? c.index + 1 : k + 1, style: style))
        }
    }

    private func detail(elevation: Double, time: Double, distance: Double?) -> String? {
        switch settings.nameDetail {
        case .none: nil
        case .date: route.hasTimes && !time.isNaN ? VideoText.date(time + utcOffset) : nil
        case .elevation: route.hasElevations && !elevation.isNaN ? VideoText.height(elevation, miles: settings.miles) : nil
        case .distance: distance.map { VideoText.distance($0, miles: settings.miles) }
        }
    }

    private static let profilePoints = 160

    /// Evenly spread along a route, as map points, for looking up how high the land is there.
    static func heightPlaces(_ route: Route) -> [(Double, Double)] {
        let p = route.points
        var k = 1
        return (0..<profilePoints).map { i in
            let d = route.metres * Double(i) / Double(profilePoints - 1)
            while k < p.count - 1, p[k].distance < d { k += 1 }
            let span = p[k].distance - p[k - 1].distance, f = span > 0 ? clamp((d - p[k - 1].distance) / span, 0, 1) : 0
            return (mix(p[k - 1].x, p[k].x, f), mix(p[k - 1].y, p[k].y, f))
        }
    }

    /// The sharpest zoom at which these places need only a handful of height tiles.
    static func heightTiles(_ places: [(Double, Double)]) -> (zoom: Int, tiles: Set<TileID>) {
        for z in stride(from: 10, to: TerrainMap.minZoom, by: -1) {
            let t = Set(places.map { TileID.containing($0.0, $0.1, z: z) })
            if t.count <= 40 { return (z, t) }
        }
        return (TerrainMap.minZoom, Set(places.map { TileID.containing($0.0, $0.1, z: TerrainMap.minZoom) }))
    }

    private mutating func makeProfile() {
        guard route.hasElevations else { return }
        let n = Self.profilePoints
        let p = route.points
        var k = 1
        var raw: [Double] = []
        for i in 0..<n {
            let d = route.metres * Double(i) / Double(n - 1)
            while k < p.count - 1, p[k].distance < d { k += 1 }
            let span = p[k].distance - p[k - 1].distance
            raw.append(mix(p[k - 1].elevation, p[k].elevation, span > 0 ? clamp((d - p[k - 1].distance) / span, 0, 1) : 0))
        }
        profile = Self.softened(raw, 1)
    }

    // MARK: The camera

    /// Averages each value with its neighbours, near ones counting most. The ends stay where they are.
    static func softened(_ v: [Double], _ sigma: Double) -> [Double] {
        guard sigma > 0.1, v.count > 2 else { return v }
        // Three passes of a plain average come close to a bell curve and cost the same for any width.
        let r = max(1, Int((sigma * 0.95).rounded()))
        var out = v
        for _ in 0..<3 {
            var sums = [0.0]
            sums.reserveCapacity(out.count + 1)
            for x in out { sums.append(sums.last! + x) }
            out = out.indices.map { i in
                let k = min(r, i, out.count - 1 - i)
                return (sums[i + k + 1] - sums[i - k]) / Double(2 * k + 1)
            }
        }
        return out
    }

    private static func directions(_ xs: [Double], _ ys: [Double], back: Int, ahead: Int, least: Double) -> [Double] {
        let n = xs.count
        var out = [Double](repeating: .nan, count: n)
        var last = Double.nan
        for i in 0..<n {
            let a = max(0, i - back), b = min(n - 1, i + ahead)
            let dx = xs[b] - xs[a], dy = ys[a] - ys[b]
            guard hypot(dx, dy) > least else { out[i] = last; continue }
            var h = atan2(dx, dy)
            if !last.isNaN { h += 2 * .pi * ((last - h) / (2 * .pi)).rounded() }
            out[i] = h
            last = h
        }
        let first = out.first { !$0.isNaN } ?? 0
        return out.map { $0.isNaN ? first : $0 }
    }

    private mutating func makeCameras(_ intro: Double, _ choices: RouteChoices) {
        let s = settings, n = travelled.count, rate = Self.rate
        let places = (0..<n).map { place(travelled[$0], leg: legAt[$0]) }
        let xs = places.map(\.x), ys = places.map(\.y)
        let metre = Geo.mapPointsPerMetre(route.points[0].lat)

        // Where the model points: straight along the line, softened a little.
        let own = Self.directions(xs, ys, back: 2, ahead: 4, least: metre * 0.05)
        headings = Self.softened(own, 4)
        // Leans grow with how fast it turns.
        leans = Self.softened(headings.indices.map { i in
            let a = max(0, i - 2), b = min(n - 1, i + 2)
            return clamp((headings[b] - headings[a]) / (Double(max(b - a, 1)) / rate) * 0.35, -0.6, 0.6)
        }, 6)

        // How much of the map to show: what's covered in the seconds around each moment.
        let reach = Int(2.6 * rate)
        var widths = (0..<n).map { i -> Double in
            var box = Box.empty
            for k in stride(from: max(0, i - reach), through: min(n - 1, i + reach), by: 6) { box.add(xs[k], ys[k]) }
            let least = 260 * Geo.mapPointsPerMetre(Geo.unproject(xs[i], ys[i]).lat)
            return log(clamp(max(box.maxX - box.minX, box.maxY - box.minY) * 0.95, least, Geo.world * 0.45))
        }
        if s.autoZoom {
            widths = Self.softened(widths, rate * (0.8 + 0.8 * s.smoothness))
        } else {
            let moving = widths.sorted()
            widths = [Double](repeating: moving[moving.count / 2], count: n)
        }
        let zoom = clamp(s.zoom, 0.1, 10)
        let calm = rate * (0.15 + 1.1 * s.smoothness)
        let cx = Self.softened(xs, calm * 0.5), cy = Self.softened(ys, calm * 0.5)
        let turn = clamp(s.rotation, -360, 360) * .pi / 180
        let tilt = clamp(s.tilt, 0, 78) * .pi / 180
        let direction = s.camera == .follow && !s.northUp
            ? Self.softened(Self.directions(xs, ys, back: Int(rate * 0.5), ahead: Int(rate * 1.4), least: metre * 2), calm * 1.4)
            : [Double](repeating: 0, count: n)

        // The whole route, for the start, the end and the still camera.
        let (w, h) = s.size(shortSide: 1080)
        let step = max(1, vertices.count / 300)
        let outline = stride(from: 0, to: vertices.count, by: step).map { (vertices[$0].x, vertices[$0].y) } + [(vertices.last!.x, vertices.last!.y)]
        let tall = s.aspect.ratio < 0.9
        let room = (side: 0.23, top: tall ? 0.42 : 0.30, bottom: tall ? 0.50 : 0.42)
        var whole = CameraView.showing(outline, heading: turn, tilt: s.camera == .overview ? tilt : min(tilt, 0.5),
                                       width: Double(w), height: Double(h), round: s.globe, room: room)
        let wholeEarth = s.globe && (CameraView.roundness(whole.width) > 0.95 || vertices.map(\.x).max()! - vertices.map(\.x).min()! > Geo.world / 4)
        if wholeEarth {
            // Too much for one side of a map: the whole Earth, turned to the middle of the journey.
            let sum = outline.reduce(V3.zero) { $0 + CameraView.direction($1.0, $1.1) } / Double(outline.count)
            var middle = length(of: sum) > 0.12 ? CameraView.mapPlace(unit(sum)) : (whole.x, whole.y)
            // Not too far north or south, or the ball seems to lie on its side.
            middle.1 = clamp(middle.1, Geo.project(38, 0).y, Geo.project(-32, 0).y)
            whole.x = middle.0 + Geo.world * ((whole.x - middle.0) / Geo.world).rounded()
            whole.y = middle.1
            whole.width = 6_371_008.8 * Geo.mapPointsPerMetre(Geo.unproject(0, middle.1).lat) * (tall ? 2.15 : 2.7)
            whole.tilt = min(tilt, 0.12)
            whole.drop = tall ? -0.13 : -0.04
        }

        // What the camera chooses by itself is never wider than the whole route, or than the Earth.
        func globeWidth(_ i: Int) -> Double { 6_371_008.8 * Geo.mapPointsPerMetre(Geo.unproject(cx[i], cy[i]).lat) }
        for i in 0..<n { widths[i] = min(widths[i], log(s.globe ? min(whole.width, globeWidth(i) * 2.3) : whole.width)) }
        // Zooming in on one leg starts and ends gently.
        let legZoom = route.legs.map { log(clamp(choices.legs[$0.id]?.zoom ?? 1, 0.1, 10)) }
        if legZoom.contains(where: { $0 != 0 }) {
            let closer = Self.softened(legAt.map { legZoom[$0] }, rate * 0.7)
            for i in 0..<n { widths[i] -= closer[i] }
        }

        cameras = (0..<n).map { i in
            let t = Double(i) / rate
            if s.camera == .overview {
                var c = whole
                c.width /= zoom
                if s.globe { c.width = min(c.width, whole.width * 1.6) }
                return c
            }
            var width = exp(widths[i]) / zoom
            if s.globe { width = min(width, globeWidth(i) * 2.75) }
            var c = CameraState(x: cx[i], y: cy[i], height: places[i].lift * 0.55, width: width, heading: direction[i] + turn, tilt: tilt,
                                drop: s.camera == .follow && !s.northUp ? 0.16 : 0.04)
            if s.camera == .orbit { c.heading = turn + (t - intro) * 0.16 }
            return c
        }
        guard s.camera != .overview else { return }
        func far(from c: CameraState) -> CameraState {
            var far = whole
            far.heading += 2 * .pi * ((c.heading - far.heading) / (2 * .pi)).rounded()
            return far
        }
        if intro > 0 {
            let end = min(Int(intro * rate), n - 1)
            var start = far(from: cameras[end])
            if wholeEarth, let first = vertices.first {
                // Turn the ball towards where the journey begins, so the first place isn't on its edge.
                let middle = unit(CameraView.direction(whole.x, whole.y) * 0.45 + CameraView.direction(first.x, first.y) * 0.55)
                let place = CameraView.mapPlace(middle)
                let scale = Geo.mapPointsPerMetre(Geo.unproject(0, place.y).lat) / Geo.mapPointsPerMetre(Geo.unproject(0, whole.y).lat)
                start.x = place.x + Geo.world * ((first.x - place.x) / Geo.world).rounded()
                start.y = place.y
                start.width *= scale
            }
            for i in 0..<end {
                let f = smooth((Double(i) / rate - intro * 0.42) / (intro * 0.58))
                cameras[i] = start.toward(cameras[i], f)
            }
        }
        if s.outro > 0 {
            let begin = min(Int(travelEnd * rate), n - 1)
            var end = far(from: cameras[begin])
            // Lifts the ball clear of the title and the totals below it.
            if s.showSummary, tall, end.drop < 0 { end.drop = -0.34 }
            let time = min(s.outro * 0.6, 2.4)
            for i in begin..<n {
                var c = cameras[i].toward(end, smooth((Double(i) / rate - travelEnd) / time))
                if s.endTurn, wholeEarth {
                    // The ball keeps turning gently until the end. Closer by, the same turn would carry the route out of view.
                    let on = max(0, Double(i) / rate - travelEnd - time * 0.4), rest = max(s.outro - time * 0.4, 0.1)
                    c.x += Geo.world * (min(0.016, 0.07 / rest) * on * smooth(on / 1.5))
                }
                cameras[i] = c
            }
        }
    }
}

/// Numbers and dates as the video shows them.
enum VideoText {
    static func count(_ n: Int) -> String { grouped(Double(n), decimals: 0) }

    static func distance(_ metres: Double, miles: Bool) -> String {
        let v = metres / (miles ? 1609.344 : 1000)
        return "\(grouped(v, decimals: v < 100 ? 1 : 0)) \(miles ? "mi" : "km")"
    }

    static func height(_ metres: Double, miles: Bool) -> String {
        "\(grouped(miles ? metres / 0.3048 : metres, decimals: 0)) \(miles ? "ft" : "m")"
    }

    static func speed(_ v: Double, miles: Bool) -> String {
        "\(grouped(v * (miles ? 2.2369363 : 3.6), decimals: 0)) \(miles ? "mph" : "km/h")"
    }

    static func date(_ local: Double) -> String {
        let (y, m, d) = GPXTime.civil(Int((local / 86400).rounded(.down)))
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(d) \(months[m - 1]) \(y)"
    }

    static func grouped(_ v: Double, decimals: Int) -> String {
        guard v.isFinite else { return "–" }
        let text = String(format: "%.\(decimals)f", abs(v))
        let parts = text.split(separator: ".")
        var whole = ""
        for (i, c) in parts[0].enumerated() {
            if i > 0, (parts[0].count - i) % 3 == 0 { whole.append(",") }
            whole.append(c)
        }
        let out = parts.count > 1 ? whole + "." + parts[1] : whole
        return v < 0 && Double(text) != 0 ? "-" + out : out
    }

    static func duration(_ seconds: Double) -> String {
        let s = Int(seconds.rounded())
        return s < 60 ? "\(s) s" : "\(s / 60):" + String(format: "%02d", s % 60)
    }
}
