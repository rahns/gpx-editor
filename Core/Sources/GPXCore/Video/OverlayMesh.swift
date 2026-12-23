import Foundation

/// The flat things over the map as triangles, so the graphics chip can draw them with the rest. Text comes from
/// pictures of it that are made once and used again.
enum OverlayMesh {
    enum Step {
        case shapes([ColorVertex])
        case text(OverlayItem.Text)
        case logo(x: Double, y: Double, height: Double, ink: OverlayItem.Ink, shadow: Bool)
    }

    static func build(_ items: [OverlayItem], width: Double, height: Double) -> [Step] {
        var out: [Step] = [], pen = Pen(width: width, height: height)
        func flush() {
            if !pen.out.isEmpty { out.append(.shapes(pen.out)); pen.out = [] }
        }
        for item in items {
            switch item {
            case .path(let p, let closed, let fill, let stroke, let line):
                if closed, let fill { pen.fill(p, fill) }
                if let stroke, line > 0 { pen.stroke(p, closed: closed, line, stroke) }
            case .circle(let x, let y, let r, let fill, let stroke, let line):
                guard r > 0 else { continue }
                let n = Int(clamp((r * 3).rounded(), 16, 72))
                let p = (0..<n).map { i -> SIMD2<Double> in
                    let a = Double(i) / Double(n) * 2 * .pi
                    return SIMD2(x + cos(a) * r, y + sin(a) * r)
                }
                if let fill { pen.fan(p, fill) }
                if let stroke, line > 0 { pen.stroke(p, closed: true, line, stroke) }
            case .box(let x, let y, let w, let h, let corner, let fill):
                guard w > 0, h > 0 else { continue }
                let r = clamp(corner, 0, min(w, h) / 2), n = r < 0.5 ? 0 : Int(clamp(r.rounded(), 4, 18))
                var p: [SIMD2<Double>] = []
                for (k, c) in [SIMD2(x + w - r, y + h - r), SIMD2(x + r, y + h - r), SIMD2(x + r, y + r), SIMD2(x + w - r, y + r)].enumerated() {
                    for i in 0...n {
                        let a = (Double(k) + (n == 0 ? 0.5 : Double(i) / Double(n))) * .pi / 2
                        p.append(n == 0 ? c : c + SIMD2(cos(a), sin(a)) * r)
                    }
                }
                pen.fan(p, fill)
            case .shade(let from, let to, let ink):
                pen.band(from, to, 0, ink.alpha, ink.color)
                pen.band(to, to < from ? 0 : height, ink.alpha, ink.alpha, ink.color)
            case .text(let t):
                guard t.size > 0.5, t.ink.alpha > 0 else { continue }
                flush()
                out.append(.text(t))
            case .logo(let x, let y, let h, let ink, let shadow):
                flush()
                out.append(.logo(x: x, y: y, height: h, ink: ink, shadow: shadow))
            }
        }
        flush()
        return out
    }

    /// Text is drawn a little too large and shown smaller, so one picture does for a range of sizes as things come closer.
    static func roundSize(_ size: Double) -> Double { pow(1.08, (log(max(size, 1)) / log(1.08) - 1e-9).rounded(.up)) }

    private struct Pen {
        let width, height: Double
        var out: [ColorVertex] = []

        init(width: Double, height: Double) { self.width = width; self.height = height }

        static func color(_ i: OverlayItem.Ink) -> SIMD4<Float> { color(i.color, i.alpha) }
        static func color(_ c: RGB, _ alpha: Double) -> SIMD4<Float> {
            let a = Float(clamp(alpha, 0, 1))
            return SIMD4(SIMD3<Float>(c.vector) * a, a)
        }

        func at(_ p: SIMD2<Double>, _ c: SIMD4<Float>) -> ColorVertex {
            ColorVertex(position: SIMD4(Float(p.x / width * 2 - 1), Float(1 - p.y / height * 2), 0, 1), color: c)
        }

        mutating func triangle(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ d: SIMD2<Double>, _ c: SIMD4<Float>) {
            out.append(at(a, c)); out.append(at(b, c)); out.append(at(d, c))
        }

        mutating func band(_ from: Double, _ to: Double, _ a: Double, _ b: Double, _ color: RGB) {
            guard from != to else { return }
            let p = at(SIMD2(0, from), Self.color(color, a)), q = at(SIMD2(width, from), Self.color(color, a))
            let r = at(SIMD2(0, to), Self.color(color, b)), s = at(SIMD2(width, to), Self.color(color, b))
            out += [p, q, r, r, q, s]
        }

        /// For shapes without hollows.
        mutating func fan(_ p: [SIMD2<Double>], _ ink: OverlayItem.Ink) {
            let c = Self.color(ink)
            for i in p.indices.dropFirst(2) { triangle(p[0], p[i - 1], p[i], c) }
        }

        /// Any outline that doesn't cross itself: cuts off one corner after another.
        mutating func fill(_ p: [SIMD2<Double>], _ ink: OverlayItem.Ink) {
            guard p.count > 2 else { return }
            func side(_ a: SIMD2<Double>, _ b: SIMD2<Double>, _ c: SIMD2<Double>) -> Double { (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x) }
            let c = Self.color(ink)
            var area = 0.0
            for i in p.indices { let q = p[(i + 1) % p.count]; area += p[i].x * q.y - q.x * p[i].y }
            let turn = area < 0 ? -1.0 : 1
            var left = Array(p.indices), i = 0, misses = 0
            while left.count > 3, misses < left.count {
                let n = left.count
                let a = p[left[(i + n - 1) % n]], b = p[left[i % n]], d = p[left[(i + 1) % n]]
                let s = side(a, b, d) * turn
                var ear = s >= 0
                if s > 0 {
                    for k in left where p[k] != a && p[k] != b && p[k] != d {
                        let q = p[k]
                        if side(a, b, q) * turn >= 0, side(b, d, q) * turn >= 0, side(d, a, q) * turn >= 0 { ear = false; break }
                    }
                }
                if ear {
                    if s > 0 { triangle(a, b, d, c) }
                    left.remove(at: i % n)
                    misses = 0
                    // Skipping one avoids long slivers.
                    i = left.isEmpty ? 0 : i % left.count
                } else {
                    i = (i + 1) % n
                    misses += 1
                }
            }
            for k in left.indices.dropFirst(2) { triangle(p[left[0]], p[left[k - 1]], p[left[k]], c) }
        }

        /// One band whose pieces share their corners, so nothing is painted twice where it's see-through.
        mutating func stroke(_ points: [SIMD2<Double>], closed: Bool, _ wide: Double, _ ink: OverlayItem.Ink) {
            func length(_ v: SIMD2<Double>) -> Double { hypot(v.x, v.y) }
            var p: [SIMD2<Double>] = []
            for q in points where p.last.map({ length($0 - q) > 0.01 }) ?? true { p.append(q) }
            if closed, p.count > 1, length(p[0] - p[p.count - 1]) < 0.01 { p.removeLast() }
            guard p.count > 1 else { return }
            let n = p.count, r = wide / 2, c = Self.color(ink)
            func way(_ i: Int) -> SIMD2<Double> { let v = p[(i + 1) % n] - p[i % n]; return v / length(v) }
            var sides: [(SIMD2<Double>, SIMD2<Double>)] = []
            for i in 0..<n {
                let before = i > 0 || closed ? way(i + n - 1) : way(i), after = i < n - 1 || closed ? way(i) : way(i - 1)
                let a = SIMD2(-before.y, before.x), b = SIMD2(-after.y, after.x)
                var m = a + b
                let l = length(m)
                m = l > 0.01 ? m / l : a
                // Not too far out at sharp corners.
                let out = m * (r / max((m * a).sum(), 0.6))
                // The ends of an open line reach out by half its width.
                let end = closed ? SIMD2<Double>.zero : i == 0 ? after * -r : i == n - 1 ? before * r : .zero
                sides.append((p[i] + out + end, p[i] - out + end))
            }
            for i in 0..<(closed ? n : n - 1) {
                let a = sides[i], b = sides[(i + 1) % n]
                triangle(a.0, a.1, b.0, c)
                triangle(b.0, a.1, b.1, c)
            }
        }
    }
}
