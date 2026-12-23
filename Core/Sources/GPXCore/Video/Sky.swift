import Foundation

/// What's behind the map: the sky's colours, made-up stars and the glow around the Earth.
struct SkyPainter {
    /// Scattered evenly over the whole sky; a few are bright, most are faint.
    private static let stars: [(direction: V3, size: Double, blink: Double, tint: V3)] = {
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random() -> Double {
            seed ^= seed << 13
            seed ^= seed >> 7
            seed ^= seed << 17
            return Double(seed >> 11) / Double(1 << 53)
        }
        return (0..<5200).map { _ in
            let z = random() * 2 - 1, a = random() * 2 * .pi, r = (1 - z * z).squareRoot(), big = pow(random(), 7), warm = random()
            return (V3(r * cos(a), r * sin(a), z), 1.1 + 3.4 * big, random() * 2 * .pi,
                    warm < 0.2 ? V3(1, 0.86, 0.70) : warm > 0.75 ? V3(0.76, 0.86, 1) : V3(1, 1, 1))
        }
    }()

    static func haze(_ s: VideoSettings, _ v: CameraView) -> RGB {
        let photo = s.mapStyle == .satellite || s.mapStyle == .hybrid
        let near: RGB = switch s.sky {
        case .day: photo ? RGB(0xB9CCDD) : s.dark ? RGB(0x20242C) : RGB(0xDDE6EC)
        case .sunset: RGB(0xF0AE7C)
        case .night: RGB(0x1B2942)
        }
        guard !s.globe else { return near }
        // Seen from very high up, what lies past the edge of a flat map is sea rather than haze.
        let sea = photo ? RGB(0x0B2038) : s.dark ? RGB(0x1A2430) : RGB(0x9FD3EE)
        return near.mixed(with: sea, smooth(log2(v.state.width / Geo.world) / 2 + 2))
    }

    private static func top(_ s: VideoSettings) -> RGB {
        switch s.sky {
        case .day: s.dark ? RGB(0x0A101E) : RGB(0x3E84C8)
        case .sunset: RGB(0x3C3A70)
        case .night: RGB(0x04060F)
        }
    }

    static func paint(_ s: VideoSettings, _ v: CameraView, _ haze: RGB, _ t: Double) -> [ColorVertex] {
        let ahead = V3(sin(v.state.heading), cos(v.state.heading), 0)
        // From far out it's space, whatever the time of day.
        let space = v.globe * smooth((v.state.width / v.radius - 0.35) / 1.0)
        let high = top(s).mixed(with: s.sky == .day ? RGB(0x0B1F42) : s.sky == .sunset ? RGB(0x1B1838) : RGB(0x04060F), space)
        let low = haze.mixed(with: high, space)

        // The edge of the Earth: straight ahead, a flat map ends at eye height and a ball a little below.
        let rim = Rim(v)
        var horizon = -1.0
        let c = v.matrix * V4(ahead.x, ahead.y, ahead.z, 0)
        if c.w > 1e-6 { horizon = c.y / c.w }
        if v.globe > 0, let r = rim.highest(v) { horizon = c.w > 1e-6 ? mix(horizon, r, v.globe) : r }
        var out: [ColorVertex] = []
        func corner(_ x: Double, _ y: Double, _ color: V3, _ alpha: Double = 1) -> ColorVertex {
            ColorVertex(position: SIMD4(Float(x), Float(y), 0.99999, 1), color: SIMD4<Float>(V4(color * alpha, alpha)))
        }
        func band(_ from: Double, _ to: Double, _ a: V3, _ b: V3) {
            out += [corner(-1, from, a), corner(1, from, a), corner(-1, to, b), corner(1, from, a), corner(1, to, b), corner(-1, to, b)]
        }
        guard horizon < 1 || space > 0 else { return [] }
        if space > 0 { band(-1, max(min(horizon, 1), -1), low.vector, low.vector) }
        if horizon < 1 { band(max(horizon, -1), max(max(horizon, -1) + 1.1, 1.01), low.vector, high.vector) }

        if s.sky == .night, s.stars {
            let u = min(v.width, v.height) / 1080
            for star in stars {
                let d = star.direction
                guard dot(d, v.forward) > 0.7 else { continue }
                let c = v.matrix * V4(d.x, d.y, d.z, 0)
                let x = c.x / c.w, y = c.y / c.w
                guard abs(x) < 1.02, abs(y) < 1.02, y > horizon || space > 0.05 else { continue }
                // Faint near the horizon, where the air is thick.
                let clear = max(smooth((y - horizon) / 0.35), space)
                let twinkle = 0.72 + 0.28 * sin(t * (1.6 + star.size * 0.5) + star.blink)
                let r = star.size * u * 1.25, alpha = clamp(star.size / 2.4, 0.35, 1) * twinkle * clear
                let rx = r / v.width * 2, ry = r / v.height * 2
                let centre = corner(x, y, star.tint, alpha), n = star.size > 2.4 ? 8 : 4
                for k in 0..<n {
                    let a = Double(k) / Double(n) * 2 * .pi, b = Double(k + 1) / Double(n) * 2 * .pi
                    out += [centre, corner(x + cos(a) * rx, y + sin(a) * ry, star.tint, alpha * 0.55), corner(x + cos(b) * rx, y + sin(b) * ry, star.tint, alpha * 0.55)]
                }
            }
        }
        if v.globe > 0 { rim.glow(v, s.sky == .sunset ? V3(1.0, 0.66, 0.42) : V3(0.45, 0.72, 1.0), v.globe * (0.35 + 0.65 * space), &out) }
        return out
    }

    /// The circle where lines of sight just graze the ball.
    private struct Rim {
        let centre: V3, a: V3, b: V3, r: Double, ball: V3

        init(_ v: CameraView) {
            ball = V3(0, 0, -v.radius)
            let to = v.eye - ball, d = length(of: to), out = to / d
            centre = ball + out * (v.radius * v.radius / d)
            r = v.radius * max(1 - v.radius * v.radius / (d * d), 0).squareRoot()
            a = unit(cross(out, abs(out.x) < 0.9 ? V3(1, 0, 0) : V3(0, 1, 0)))
            b = cross(out, a)
        }

        func at(_ k: Int, _ n: Int, _ grow: Double) -> V3 {
            let t = Double(k) / Double(n) * 2 * .pi
            return centre + (a * cos(t) + b * sin(t)) * (r * grow)
        }

        func highest(_ v: CameraView) -> Double? {
            var top: Double?
            for k in 0..<180 {
                let c = v.clip(at(k, 180, 1))
                if c.w > v.distance * 0.03, abs(c.x) < c.w * 1.3 { top = max(top ?? -.infinity, c.y / c.w) }
            }
            return top
        }

        func glow(_ v: CameraView, _ color: V3, _ strength: Double, _ out: inout [ColorVertex]) {
            let n = 240
            // As wide as the air looks from space, but never more than a sliver of the picture.
            let wide = min(0.10, 0.10 * v.state.width / r)
            let steps: [(Double, Double)] = [(0.985, 0.95), (1 + wide * 0.12, 0.62), (1 + wide * 0.4, 0.24), (1 + wide, 0)]
            for k in 0..<n {
                for (s, e) in zip(steps, steps.dropFirst()) {
                    let p = [v.clip(at(k, n, s.0)), v.clip(at(k + 1, n, s.0)), v.clip(at(k, n, e.0)), v.clip(at(k + 1, n, e.0))]
                    guard p.allSatisfy({ $0.w > v.distance * 0.03 }) else { continue }
                    func corner(_ c: V4, _ alpha: Double) -> ColorVertex {
                        let f = alpha * strength
                        return ColorVertex(position: SIMD4(Float(c.x / c.w), Float(c.y / c.w), 0.99999, 1), color: SIMD4<Float>(V4(color * f, f)))
                    }
                    out += [corner(p[0], s.1), corner(p[1], s.1), corner(p[2], e.1), corner(p[1], s.1), corner(p[3], e.1), corner(p[2], e.1)]
                }
            }
        }
    }

    /// The map stops short of the poles; caps close the ball.
    static func poles(_ s: VideoSettings, _ v: CameraView, _ light: Double) -> [ColorVertex] {
        guard v.globe > 0.5 else { return [] }
        let photo = s.mapStyle == .satellite || s.mapStyle == .hybrid
        let north = photo ? V3(0.80, 0.86, 0.91) : s.dark ? V3(0.12, 0.16, 0.21) : V3(0.62, 0.83, 0.93)
        let south = photo ? V3(0.90, 0.93, 0.95) : s.dark ? V3(0.20, 0.22, 0.25) : V3(0.96, 0.96, 0.95)
        var out: [ColorVertex] = []
        for (z, color) in [(1.0, north), (-1.0, south)] {
            // Only when all of it faces this way; the map hides the rest.
            func place(_ k: Int, _ ring: Double) -> V3 {
                let t = Double(k) / 48 * 2 * .pi, a = ring * 5.2 * .pi / 180
                return V3(sin(a) * cos(t), sin(a) * sin(t), cos(a) * z)
            }
            for k in 0..<48 {
                let d = [V3(0, 0, z), place(k, 1), place(k + 1, 1)]
                let p = d.map { v.ballPlace($0) }
                guard p.allSatisfy({ dot($0 + V3(0, 0, v.radius), v.eye - $0) > 0 }) else { continue }
                for q in p { out.append(ColorVertex(position: SIMD4<Float>({ var c = v.clip(q); c.z = c.w * 0.99999; return c }()), color: SIMD4<Float>(V4(color * light, 1)))) }
            }
        }
        return out
    }
}

/// Country and state borders, from Natural Earth (public domain). None of the photo maps have them.
struct BorderLines: Sendable {
    struct Line: Sendable {
        let box: Box
        let points: [SIMD2<Double>]
        /// The same, as seen from the centre of the Earth. Only for lines from `lines(_:step:)`.
        var directions: [V3] = []
    }
    enum Group { case countries, states }

    private let countries: [Line]
    private let states: [Line]

    /// Rougher copies for seeing them from further off, made when they're first needed.
    private final class Copies: @unchecked Sendable {
        let lock = NSLock()
        var made: [Group: [Int: [Line]]] = [:]
    }
    private let copies = Copies()

    var isEmpty: Bool { countries.isEmpty }

    /// The lines without points closer together than about `step`: between half of it and all of it.
    func lines(_ g: Group, step: Double) -> [Line] {
        let level = Int(log2(max(step, 1)).rounded(.down)), near = pow(2, Double(level))
        copies.lock.lock()
        defer { copies.lock.unlock() }
        if let l = copies.made[g]?[level] { return l }
        let out = (g == .countries ? countries : states).compactMap { l -> Line? in
            // Too small to see from there.
            if l.points.isEmpty || max(l.box.maxX - l.box.minX, l.box.maxY - l.box.minY) < near * 0.6 { return nil }
            var points: [SIMD2<Double>] = []
            for (i, p) in l.points.enumerated() {
                if i > 0, i < l.points.count - 1, let last = points.last, abs(p.x - last.x) < near, abs(p.y - last.y) < near { continue }
                points.append(p)
            }
            return Line(box: l.box, points: points, directions: points.map { CameraView.direction($0.x, $0.y) })
        }
        // The camera doesn't stay at one height; a few levels are plenty.
        if copies.made[g, default: [:]].count > 5 { copies.made[g] = [:] }
        copies.made[g, default: [:]][level] = out
        return out
    }

    static let none = BorderLines(countries: [], states: [])

    private init(countries: [Line], states: [Line]) {
        self.countries = countries
        self.states = states
    }

    /// Two groups of lines; each point is stored as the step from the one before.
    init?(_ data: Data) {
        let b = [UInt8](data)
        guard b.count > 8, b.starts(with: Array("BRD1".utf8)) else { return nil }
        var i = 4
        let unit = Geo.world / Double(1 << 24)
        func fixed(_ n: Int) -> Int? {
            guard i + n <= b.count else { return nil }
            defer { i += n }
            return (0..<n).reduce(0) { $0 | Int(b[i + $1]) << (8 * $1) }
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
        func group() -> [Line]? {
            guard let n = fixed(4) else { return nil }
            var out: [Line] = []
            for _ in 0..<n {
                guard let count = fixed(2) else { return nil }
                var x = 0, y = 0, box = Box.empty, points: [SIMD2<Double>] = []
                points.reserveCapacity(count)
                for _ in 0..<count {
                    guard let dx = step(), let dy = step() else { return nil }
                    x += dx
                    y += dy
                    let p = SIMD2(Double(x) * unit, Double(y) * unit)
                    points.append(p)
                    box.add(p.x, p.y)
                }
                out.append(Line(box: box, points: points))
            }
            return out
        }
        guard let c = group(), let s = group() else { return nil }
        countries = c
        states = s
    }
}
