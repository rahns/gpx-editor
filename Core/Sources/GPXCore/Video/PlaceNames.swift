import Foundation

/// The names of countries and big cities, from Natural Earth (public domain).
struct PlaceNames: Sendable {
    struct Place: Sendable {
        let name: String
        let x, y: Double
        /// The web map zoom at which it's worth showing, and past which a country fills the view.
        let from, to: Double
        let isCountry: Bool
        let isCapital: Bool
    }
    let places: [Place]

    static let none = PlaceNames(places: [])

    private init(places: [Place]) { self.places = places }

    func renamed(_ name: (Place) -> String) -> PlaceNames {
        PlaceNames(places: places.map { Place(name: name($0), x: $0.x, y: $0.y, from: $0.from, to: $0.to, isCountry: $0.isCountry, isCapital: $0.isCapital) })
    }

    init(_ data: Data) {
        places = String(decoding: data, as: UTF8.self).split(separator: "\n").compactMap { line in
            let c = line.split(separator: "\t").map(String.init)
            guard c.count == 6, let lat = Double(c[2]), let lon = Double(c[3]), let from = Double(c[4]), let to = Double(c[5]) else { return nil }
            let p = Geo.project(lat, lon), country = c[0] == "c"
            return Place(name: c[1], x: p.x, y: p.y, from: from, to: country ? to : 99, isCountry: country, isCapital: !country && to == 1)
        }
    }

    /// The names in view. Everything fades smoothly, as the most important name in a crowded spot pushes the others out.
    func items(_ s: VideoSettings, _ v: CameraView, over overlay: [OverlayItem], traveller: (x: Double, y: Double, size: Double)?,
               ground: (Double, Double) -> Double, measure: (String, Double, OverlayItem.Weight) -> Double) -> [OverlayItem] {
        guard s.countryNames || s.cityNames else { return [] }
        let u = min(v.width, v.height) / 1080 * s.placeNameSize
        let bright = s.mapStyle == .standard || s.mapStyle == .muted, onLight = bright && !s.dark && s.sky != .night
        let ink = onLight ? RGB(0x2A3140) : RGB.white
        let zoom = log2(Geo.world * 1.75 / v.state.width)
        let fog = TilePicker.fog(v)
        let reach = v.globe > 0.99 ? Geo.world / 2 : min(v.distance * 8, Geo.world / 2)

        // What's written already comes first.
        var written: [String: Double] = [:]
        var taken: [(box: Box, alpha: Double)] = overlay.compactMap { item in
            if case .circle(let x, let y, let r, let fill?, _?, _) = item { return (Box(minX: x - r, minY: y - r, maxX: x + r, maxY: y + r), fill.alpha) }
            guard case .text(let t) = item, t.ink.alpha > 0.02 else { return nil }
            written[t.string.lowercased()] = t.ink.alpha
            let wide = measure(t.string, t.size, t.weight) / 2, high = t.size * 0.75
            let mid = t.align == .left ? t.x + wide : t.align == .right ? t.x - wide : t.x
            return (Box(minX: mid - wide, minY: t.y - high, maxX: mid + wide, maxY: t.y + high), t.ink.alpha)
        }
        if let t = traveller { taken.append((Box(minX: t.x - t.size * 0.5, minY: t.y - t.size * 0.6, maxX: t.x + t.size * 0.5, maxY: t.y + t.size * 0.3), 1)) }

        var out: [OverlayItem] = []
        for p in places where p.isCountry ? s.countryNames : s.cityNames {
            guard p.from < zoom + 0.8 else { continue }
            let x = p.x + Geo.world * ((v.state.x - p.x) / Geo.world).rounded()
            guard abs(x - v.state.x) < reach, abs(p.y - v.state.y) < reach else { continue }
            let at = v.local(x, p.y, metres: ground(x, p.y))
            var alpha = 1.0
            if v.globe > 0 {
                // Gone before they'd be squashed against the edge of the ball.
                let slant = dot(v.axes(x, p.y).up, unit(v.eye - at))
                alpha *= mix(1, smooth((slant - 0.16) / 0.22), v.globe)
            }
            guard alpha > 0.01, let q = v.screen(at) else { continue }
            let level = zoom - log2(max(q.depth / v.distance, 0.3))
            alpha *= smooth((level - p.from + 0.35) / 0.7) * smooth((p.to + 1.4 - level) / 0.8)
            alpha *= 1 - smooth((q.depth - fog.start) / max(fog.end - fog.start, 1) * 1.4)
            guard alpha > 0.01 else { continue }

            let weight: OverlayItem.Weight = p.isCountry ? .heavy : .semibold
            let size = (p.isCountry ? (p.from < 2.6 ? 40.0 : 34) : p.isCapital ? 30 : 27) * u * clamp(v.distance / q.depth, 0.72, 1.12)
            let wide = measure(p.name, size, weight), high = size * 1.15, dot = p.isCountry ? 0 : size * 0.62
            let box = Box(minX: q.x - (p.isCountry ? wide / 2 : dot * 0.5), minY: q.y - high / 2, maxX: q.x + (p.isCountry ? wide / 2 : wide + dot), maxY: q.y + high / 2)
            guard box.maxX > 0, box.minX < v.width, box.maxY > 0, box.minY < v.height else { continue }
            let pad = 26 * u
            // A label on a pin says it already.
            var free = 1 - (written[p.name.lowercased()] ?? 0)
            for t in taken {
                let gap = max(max(t.box.minX - box.maxX, box.minX - t.box.maxX), max(t.box.minY - box.maxY, box.minY - t.box.maxY))
                if gap < pad { free *= 1 - t.alpha * smooth((pad - gap) / pad) }
            }
            alpha *= smooth((free - 0.3) / 0.6)
            // Cut off by the side of the picture.
            alpha *= smooth((min(box.minX, v.width - box.maxX) + 30 * u) / (40 * u))
            guard alpha > 0.03 else { continue }
            taken.append((box, alpha))
            if !p.isCountry {
                out.append(.circle(x: q.x, y: q.y, r: size * 0.17, fill: .init(ink, alpha), stroke: .init(onLight ? .white : RGB(0x14171F), 0.7 * alpha), width: size * 0.07))
            }
            out.append(.text(.init(string: p.name, x: p.isCountry ? q.x : q.x + dot, y: q.y, size: size, weight: weight,
                                   ink: .init(ink, (p.isCountry ? 0.90 : 0.96) * alpha), align: p.isCountry ? .centre : .left, shadow: !onLight)))
        }
        return out
    }
}
