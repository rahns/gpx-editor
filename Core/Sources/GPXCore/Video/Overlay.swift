import Foundation

/// Flat things drawn over the map: pins, labels and numbers. Pixels from the top left.
enum OverlayItem: Sendable {
    enum Weight: Sendable { case regular, semibold, heavy }
    enum Align: Sendable { case left, centre, right }
    struct Ink: Equatable, Sendable {
        var color: RGB
        var alpha = 1.0
        init(_ color: RGB, _ alpha: Double = 1) { self.color = color; self.alpha = alpha }
        func faded(_ f: Double) -> Ink { Ink(color, alpha * f) }
    }
    struct Text: Sendable {
        var string: String
        /// The middle of the line's height; `align` says which end `x` is.
        var x, y: Double
        var size: Double
        var weight = Weight.semibold
        var ink = Ink(.white)
        var align = Align.centre
        var shadow = true
        /// Clockwise, radians.
        var turn = 0.0
        var mirrored = false
    }

    case path([SIMD2<Double>], closed: Bool, fill: Ink?, stroke: Ink?, width: Double)
    case circle(x: Double, y: Double, r: Double, fill: Ink?, stroke: Ink?, width: Double)
    case box(x: Double, y: Double, width: Double, height: Double, corner: Double, fill: Ink)
    case text(Text)
    /// A shade across the whole width, from clear at `from` to full at `to`.
    case shade(from: Double, to: Double, ink: Ink)
    /// Apple's own Maps logo, as it stands on every one of its maps. `y` is its middle, `x` its left end.
    case logo(x: Double, y: Double, height: Double, ink: Ink, shadow: Bool)
}

/// Lays out everything written on the video.
struct OverlayLayout {
    typealias Ink = OverlayItem.Ink

    let board: Storyboard
    let view: CameraView
    let time: Double
    let here: Storyboard.Place
    let metres: Double
    /// The width of a line of text in pixels.
    let measure: (String, Double, OverlayItem.Weight) -> Double
    /// Where a spot on the ground is on screen, or nil if a hill is in front of it.
    let spot: (Double, Double, Double) -> (x: Double, y: Double, depth: Double)?
    let traveller: (x: Double, y: Double, size: Double)?
    let local: LocalNames?

    private(set) var items: [OverlayItem] = []

    private var s: VideoSettings { board.settings }
    private var w: Double { view.width }
    private var h: Double { view.height }
    /// One pixel of a 1080-wide video.
    private var u: Double { min(w, h) / 1080 }
    private var tall: Bool { w / h < 0.7 }
    private var edge: (side: Double, top: Double, bottom: Double) {
        tall && s.clearOfButtons ? (w * 0.06, h * 0.125, h * 0.205) : (min(w, h) * 0.05, min(w, h) * 0.05, min(w, h) * 0.05)
    }

    static func build(_ board: Storyboard, _ view: CameraView, _ time: Double, _ here: Storyboard.Place, _ metres: Double,
                      measure: @escaping (String, Double, OverlayItem.Weight) -> Double,
                      spot: @escaping (Double, Double, Double) -> (x: Double, y: Double, depth: Double)?,
                      traveller: (x: Double, y: Double, size: Double)?, direction: Double, local: LocalNames? = nil) -> [OverlayItem] {
        var l = OverlayLayout(board: board, view: view, time: time, here: here, metres: metres, measure: measure, spot: spot, traveller: traveller, local: local)
        l.pins()
        l.marker(direction)
        l.names()
        l.countryCard()
        l.information()
        return l.items
    }

    private mutating func write(_ string: String, _ x: Double, _ y: Double, _ size: Double, _ weight: OverlayItem.Weight = .semibold,
                                _ ink: Ink = Ink(.white), _ align: OverlayItem.Align = .centre, room: Double = .infinity, shadow: Bool = true) {
        guard ink.alpha > 0.01, !string.isEmpty else { return }
        let (text, size) = fit(string, size, weight, room)
        items.append(.text(.init(string: text, x: x, y: y, size: size, weight: weight, ink: ink, align: align, shadow: shadow)))
    }

    /// Smaller first, then shorter.
    private func fit(_ string: String, _ size: Double, _ weight: OverlayItem.Weight, _ room: Double) -> (String, Double) {
        let width = measure(string, size, weight)
        guard width > room else { return (string, size) }
        let least = size * max(room / width, 0.62)
        if measure(string, least, weight) <= room * 1.01 { return (string, least) }
        var text = string
        while text.count > 1, measure(text + "…", least, weight) > room { text.removeLast() }
        return (text.trimmingCharacters(in: .whitespaces) + "…", least)
    }

    // MARK: The look

    /// What text is written on, and in.
    private var card: Ink { s.textLook == .dark ? Ink(RGB(0x10131A), 0.80) : Ink(.white, 0.94) }
    private var ink: RGB { s.textLook == .light ? RGB(0x14171F) : .white }

    /// Long titles go on two lines before they get smaller.
    private func lines(_ string: String, _ size: Double, _ room: Double) -> [String] {
        let words = string.split(separator: " ").map(String.init)
        guard words.count > 1, measure(string, size, .heavy) > room else { return string.isEmpty ? [] : [string] }
        let cuts = (1..<words.count).map { k in (words[..<k].joined(separator: " "), words[k...].joined(separator: " ")) }
        let best = cuts.min { max(measure($0.0, size, .heavy), measure($0.1, size, .heavy)) < max(measure($1.0, size, .heavy), measure($1.1, size, .heavy)) }!
        return [best.0, best.1]
    }

    /// How strongly the numbers show now.
    private var panelAlpha: Double {
        guard hasPanel else { return 0 }
        let intro = max(s.intro, 0)
        let alpha = intro > 0 ? smooth((time - max(0, intro - 0.5)) / 0.5) : 1
        return s.showSummary && s.outro > 0.8 ? alpha * smooth(1 - (time - board.travelEnd - 0.2) / 0.4) : alpha
    }

    /// Pins and names fade where the numbers are, or neither could be read.
    private func besidePanel(_ y: Double) -> Double {
        let gone = s.infoPlace == .top ? smooth((edge.top + panelHeight + 50 * u - y) / (60 * u)) : smooth((y - (h - edge.bottom - panelHeight - 50 * u)) / (60 * u))
        let behind = s.infoPlace == .top ? 1.0 : 1 - smooth((y - (h - edge.bottom + 40 * u)) / (50 * u))
        return 1 - 0.92 * gone * behind * panelAlpha
    }

    // MARK: Pins

    /// Things further off are smaller, but never unreadable.
    private func far(_ depth: Double) -> Double { clamp(view.distance / depth, 0.45, 1.25) }

    private mutating func pins() {
        let color = Ink(s.pinColor), light = Ink(.white)
        var shown: [(pin: Storyboard.Pin, x: Double, y: Double, depth: Double, age: Double)] = []
        for p in board.pins where p.style != nil {
            let age = time - p.time
            guard age >= 0, s.pinsStay || age < 1.6, let q = spot(p.x, p.y, 0),
                  q.x > -80 * u, q.x < w + 80 * u, q.y > -20 * u, q.y < h + 160 * u else { continue }
            shown.append((p, q.x, q.y, q.depth, age))
        }
        shown.sort { $0.depth > $1.depth }
        for p in shown {
            let k = u * s.pinSize * far(p.depth) * (1 - view.farOut * (shown.count > 15 ? 0.55 : 0.3))
            let fade = s.pinsStay ? 1 : clamp((1.6 - p.age) / 0.4, 0, 1)
            let arrive = s.pinDrop ? clamp(p.age / 0.45, 0, 1) : 1
            let fall = s.pinDrop ? (1 - Self.bounce(arrive)) * 150 * k : 0
            let ink = color.faded(fade * clamp(arrive * 4, 0, 1) * besidePanel(p.y - 40 * k)), white = light.faded(ink.alpha)
            let x = p.x, y = p.y - fall
            if p.pin.style != .dot {
                items.append(.circle(x: p.x, y: p.y, r: 7 * k, fill: Ink(.black, 0.30 * ink.alpha), stroke: nil, width: 0))
            }
            switch p.pin.style ?? .dot {
            case .dot:
                items.append(.circle(x: x, y: y, r: 13 * k * (s.pinDrop ? Self.bounce(arrive) : 1), fill: ink, stroke: white, width: 5 * k))
            case .pin, .number:
                // A drop: most of a circle, drawn down to a point.
                let r = 27 * k, cy = y - 62 * k
                var outline = [SIMD2(x, y)]
                for i in 0...22 {
                    let a = Double.pi * (0.86 + 1.28 * Double(i) / 22)
                    outline.append(SIMD2(x + cos(a) * r, cy + sin(a) * r))
                }
                items.append(.path(outline, closed: true, fill: ink, stroke: white, width: 4 * k))
                if p.pin.style == .number {
                    let digits = "\(p.pin.number)"
                    write(digits, x, cy, (digits.count < 3 ? 30 : digits.count == 3 ? 22 : 17) * k, .heavy, white, shadow: false)
                } else {
                    items.append(.circle(x: x, y: cy, r: 10 * k, fill: white, stroke: nil, width: 0))
                }
            case .flag:
                items.append(.path([SIMD2(x, y), SIMD2(x, y - 88 * k)], closed: false, fill: nil, stroke: white, width: 5 * k))
                let wave = sin(time * 5 + p.x * 0.01) * 4 * k
                items.append(.path([SIMD2(x + 2 * k, y - 88 * k), SIMD2(x + 54 * k, y - 70 * k + wave), SIMD2(x + 2 * k, y - 50 * k)],
                                   closed: true, fill: ink, stroke: white, width: 3 * k))
            }
        }
    }

    /// 0 to 1, landing with a small bounce.
    static func bounce(_ t: Double) -> Double {
        if t < 0.6 { return (t / 0.6) * (t / 0.6) }
        if t < 0.85 { let v = (t - 0.725) / 0.125; return 1 - 0.10 * (1 - v * v) }
        if t < 1 { let v = (t - 0.925) / 0.075; return 1 - 0.025 * (1 - v * v) }
        return 1
    }

    // MARK: The traveller, when it's flat

    /// Emoji drawn pointing up and to the right; they turn with the route. The others face left and are only mirrored.
    private static let pointing: Set<Character> = ["✈️", "🚀", "🛩️", "✈", "🛩"]

    private mutating func marker(_ direction: Double) {
        guard let p = traveller else { return }
        let grow = clamp(time / 0.35, 0, 1)
        switch s.marker {
        case .dot:
            let r = 19 * u * s.markerSize * grow, beat = (time * 0.8).truncatingRemainder(dividingBy: 1)
            items.append(.circle(x: p.x, y: p.y, r: r * (1.2 + 1.7 * beat), fill: Ink(s.markerColor, 0.32 * (1 - beat)), stroke: nil, width: 0))
            items.append(.circle(x: p.x, y: p.y, r: r, fill: Ink(s.markerColor), stroke: Ink(.white), width: 6 * u * s.markerSize))
        case .emoji:
            let first = s.emoji.first ?? "📍"
            var t = OverlayItem.Text(string: String(first), x: p.x, y: p.y, size: 105 * u * s.markerSize * grow, weight: .regular)
            if s.markerTurns {
                if Self.pointing.contains(first) { t.turn = direction - .pi / 4 } else { t.mirrored = sin(direction) > 0 }
            }
            if first == "📍" { t.y -= 48 * u * s.markerSize }
            if t.size > 1 { items.append(.text(t)) }
        case .model, .image, .none: break
        }
    }

    // MARK: Names

    private mutating func names() {
        guard s.names != .never else { return }
        let stay = max(1.9, s.stopHold + 1.1)
        func presence(_ p: Storyboard.Pin) -> Double {
            let age = time - p.time
            guard age >= 0 else { return 0 }
            let inn = clamp((age - 0.12) / 0.25, 0, 1)
            return s.names == .stay && s.namePlace == .atPin ? inn : inn * clamp((stay - age) / 0.35, 0, 1)
        }
        if s.namePlace == .banner {
            if let p = board.pins.last(where: { $0.name != nil && time >= $0.time }), presence(p) > 0 { banner(p, presence(p)) }
            return
        }
        var taken: [Box] = []
        // The newest name wins its space.
        for p in board.pins.reversed() {
            guard let name = p.name else { continue }
            let present = presence(p)
            guard present > 0, let q = spot(p.x, p.y, 0), q.x > 0, q.x < w, q.y > 0, q.y < h * 1.05 else { continue }
            let k = u * s.nameSize * max(far(q.depth), 0.7)
            let size = 37 * k, small = 26 * k, pad = 24 * k
            // Labels are always on a card: straight on the map they'd drown in it.
            let paper = s.textLook == .dark ? card : Ink(.white, 0.97), print = s.textLook == .dark ? RGB.white : RGB(0x14171F)
            let room = w * 0.72
            let (text, fitted) = fit(name, size, .heavy, room)
            let wide = max(measure(text, fitted, .heavy), p.detail.map { measure($0, small, .semibold) } ?? 0) + 2 * pad
            let high = (p.detail == nil ? 1.55 : 2.62) * size
            var bottom = q.y - 12 * k - (p.style == nil ? 10 : p.style == .dot ? 26 : 102) * u * s.pinSize * far(q.depth)
            if let t = traveller {
                // Make way for whatever stands on the pin.
                let near = 1 - clamp(hypot(t.x - q.x, t.y - q.y) / max(t.size, 1), 0, 1)
                bottom = mix(bottom, min(bottom, t.y - t.size * 0.62), smooth(near * 1.6))
            }
            let x = clamp(q.x, min(wide / 2 + 12 * u, w / 2), max(w - wide / 2 - 12 * u, w / 2))
            let box = Box(minX: x - wide / 2, minY: bottom - high, maxX: x + wide / 2, maxY: bottom)
            if taken.contains(where: { $0.intersects(box) }) { continue }
            taken.append(box)
            let alpha = present * besidePanel(box.maxY)
            items.append(.box(x: box.minX, y: box.minY, width: wide, height: high, corner: p.detail == nil ? high / 2 : 26 * k, fill: paper.faded(alpha)))
            // A little tail pointing at the place.
            let tip = clamp(q.x, box.minX + 34 * k, box.maxX - 34 * k)
            items.append(.path([SIMD2(tip - 11 * k, box.maxY - 1), SIMD2(tip + 11 * k, box.maxY - 1), SIMD2(tip, box.maxY + 11 * k)], closed: true,
                               fill: paper.faded(alpha), stroke: nil, width: 0))
            write(text, x, p.detail == nil ? box.minY + high / 2 : box.minY + size * 0.92, fitted, .heavy, Ink(print, alpha), shadow: false)
            if let d = p.detail { write(d, x, box.minY + size * 1.93, small, .semibold, Ink(print, 0.62 * alpha), shadow: false) }
        }
    }

    private mutating func banner(_ p: Storyboard.Pin, _ alpha: Double) {
        guard let name = p.name else { return }
        let k = u * s.nameSize
        let rise = (1 - smooth(alpha)) * 26 * k
        let panel = s.infoPlace == .bottom && hasPanel ? panelHeight + 34 * u : 0
        let y = h - edge.bottom - panel - (p.detail == nil ? 48 : 92) * k + rise
        write(name, w / 2, y, 84 * k, .heavy, Ink(.white, alpha), room: w - 2 * edge.side)
        if let d = p.detail { write(d, w / 2, y + 68 * k, 40 * k, .semibold, Ink(.white, 0.92 * alpha), room: w - 2 * edge.side) }
    }

    // MARK: Title, numbers and summary

    private var stats: [(label: String, value: String)] {
        let r = board.route
        var out: [(String, String)] = []
        if s.showDistance {
            var m = metres
            if !s.joinGaps { m -= r.legs.prefix(here.leg).filter(\.isGap).reduce(0) { $0 + $1.metres } }
            out.append(("Distance", VideoText.distance(max(0, m), miles: s.miles)))
        }
        if s.showSpeed, r.hasTimes { out.append(("Speed", here.speed.isNaN ? "–" : VideoText.speed(here.speed, miles: s.miles))) }
        if s.showElevation, r.hasElevations { out.append(("Elevation", VideoText.height(here.elevation, miles: s.miles))) }
        if s.showDay, r.hasTimes { out.append(("Day", VideoText.count(board.day(here.time)))) }
        if s.showCountries, !board.visits.isEmpty { out.append(("Countries", "\(board.visits.last { $0.time <= time }?.number ?? 0)")) }
        if s.showDate, r.hasTimes { out.append(("Date", VideoText.date(here.time + board.utcOffset))) }
        return out
    }

    private var hasProfile: Bool { s.showProfile && board.profile.count > 2 }
    private var hasPanel: Bool { !stats.isEmpty || hasProfile || s.showProgress }
    private var k: Double { u * s.infoSize }
    private var panelHeight: Double {
        var v = 0.0
        if !stats.isEmpty { v += 122 * k }
        if hasProfile { v += 128 * k }
        if s.showProgress { v += (v == 0 ? 40 : 22) * k }
        return v
    }

    private mutating func information() {
        let intro = max(s.intro, 0), end = board.travelEnd
        let hasTitle = s.showTitle && !(s.title.isEmpty && s.subtitle.isEmpty) && intro > 0.4
        if hasTitle {
            let alpha = smooth(time / 0.35) * smooth((intro - time) / 0.4)
            let room = w - 2 * edge.side, size = 112 * u
            let title = lines(s.title, size, room)
            items.append(.shade(from: edge.top + 420 * u, to: 0, ink: Ink(.black, 0.42 * alpha)))
            var y = edge.top + 62 * u
            // Rises into place.
            let rise = (1 - smooth(time / 0.5)) * 30 * u
            for line in title { write(line, w / 2, y + rise, size, .heavy, Ink(.white, alpha), room: room); y += size * 1.04 }
            write(s.subtitle, w / 2, y + rise + (title.isEmpty ? 0 : -14 * u), 46 * u, .semibold, Ink(.white, 0.92 * alpha), room: room)
        }
        let summary = s.showSummary && s.outro > 0.8
        if s.openingTotals, intro > 0.8 { self.summary(smooth((time - 0.3) / 0.4) * smooth((intro - 0.1 - time) / 0.4), titled: false) }
        if panelAlpha > 0.01 { panel(panelAlpha) }
        if summary, time > end + 0.4 { self.summary(smooth((time - end - 0.5) / 0.5)) }
        credit()
    }

    private mutating func panel(_ alpha: Double) {
        // A card is no wider than what's on it.
        let content = hasProfile || s.showProgress || s.textLook == .clear ? 960 * u * max(1, s.infoSize) : Double(stats.count) * 340 * k
        let wide = min(w - 2 * edge.side, content), high = panelHeight
        let x = (w - wide) / 2, y = s.infoPlace == .top ? edge.top : h - edge.bottom - high
        let ink = ink
        if s.textLook == .clear {
            if s.infoPlace == .top { items.append(.shade(from: y + high * 2, to: 0, ink: Ink(.black, 0.50 * alpha))) }
            else { items.append(.shade(from: y - high * 0.9, to: h, ink: Ink(.black, 0.50 * alpha))) }
        } else {
            items.append(.box(x: x, y: y, width: wide, height: high, corner: min(40 * k, high / 2), fill: card.faded(alpha)))
        }
        var top = y
        let stats = stats
        if !stats.isEmpty {
            let column = (wide - 24 * k) / Double(stats.count)
            // All the same size, whichever needs the most room.
            let full = (stats.count > 3 ? 42 : stats.count == 3 ? 50 : 60) * k, room = column - 20 * k
            let size = stats.map { full * min(1, room / max(measure($0.value, full, .heavy), 1)) }.min() ?? full
            for (i, stat) in stats.enumerated() {
                let cx = x + 12 * k + column * (Double(i) + 0.5)
                write(stat.value, cx, top + 48 * k, max(size, full * 0.6), .heavy, Ink(ink, alpha), room: room, shadow: s.textLook == .clear)
                write(stat.label, cx, top + 95 * k, 25 * k, .semibold, Ink(ink, 0.70 * alpha), room: room, shadow: s.textLook == .clear)
            }
            top += 122 * k
        }
        let inset = 30 * k, done = board.route.metres > 0 ? clamp(metres / board.route.metres, 0, 1) : 0
        if hasProfile {
            let v = board.profile, lo = v.min() ?? 0, hi = max(v.max() ?? 1, lo + 20)
            let left = x + inset, span = wide - 2 * inset, base = top + 104 * k, tallness = 84 * k
            func at(_ i: Double) -> SIMD2<Double> {
                let j = min(Int(i), v.count - 2)
                return SIMD2(left + span * i / Double(v.count - 1), base - tallness * (0.08 + 0.92 * (mix(v[j], v[j + 1], i - Double(j)) - lo) / (hi - lo)))
            }
            let all = v.indices.map { at(Double($0)) }
            items.append(.path([SIMD2(left, base)] + all + [SIMD2(left + span, base)], closed: true, fill: Ink(ink, 0.24 * alpha), stroke: nil, width: 0))
            let here = done * Double(v.count - 1), head = at(here)
            let part = all.prefix(Int(here) + 1) + [head]
            items.append(.path([SIMD2(left, base)] + part + [SIMD2(head.x, base)], closed: true, fill: Ink(s.lineColor, 0.95 * alpha), stroke: nil, width: 0))
            items.append(.circle(x: head.x, y: head.y, r: 9 * k, fill: Ink(.white, alpha), stroke: Ink(s.lineColor, alpha), width: 4 * k))
            top += 128 * k
        }
        if s.showProgress {
            let bar = 9 * k, by = top == y ? y + high / 2 - bar / 2 : top - 6 * k
            items.append(.box(x: x + inset, y: by, width: wide - 2 * inset, height: bar, corner: bar / 2, fill: Ink(ink, 0.24 * alpha)))
            items.append(.box(x: x + inset, y: by, width: max(bar, (wide - 2 * inset) * done), height: bar, corner: bar / 2, fill: Ink(s.lineColor, alpha)))
        }
    }

    private mutating func summary(_ alpha: Double, titled: Bool = true) {
        guard alpha > 0.01 else { return }
        let rows = s.totals.compactMap { board.total($0) }
        let clear = s.textLook == .clear, ink = ink
        let across = max(1, w / h > 1.2 ? min(rows.count, 6) : rows.count == 4 ? 2 : min(rows.count, 3))
        let deep = (rows.count + across - 1) / across, line = 158 * u
        let wide = min(w - 2 * edge.side, w / h > 1.2 ? 300 * u * Double(across) : 940 * u), size = 78 * u
        let title = titled && s.showTitle ? lines(s.title, size, wide - 70 * u) : []
        let second = titled && s.showTitle ? s.subtitle : ""
        guard !rows.isEmpty || !title.isEmpty || !second.isEmpty else { return }
        let under = Double(title.count) * size * 1.06
        let heading = under + (second.isEmpty ? 0 : 68 * u) + (title.isEmpty && second.isEmpty ? 0 : 26 * u)
        let high = heading + Double(deep) * line + 38 * u
        let x = (w - wide) / 2, y = h - edge.bottom - high + (1 - alpha) * 30 * u
        if clear { items.append(.shade(from: y - 170 * u, to: min(y + high * 0.9, h), ink: Ink(.black, 0.62 * alpha))) }
        else { items.append(.box(x: x, y: y, width: wide, height: high, corner: 48 * u, fill: card.faded(alpha))) }
        for (i, line) in title.enumerated() {
            write(line, w / 2, y + 78 * u + Double(i) * size * 1.06, size, .heavy, Ink(ink, alpha), room: wide - 70 * u, shadow: clear)
        }
        if !second.isEmpty { write(second, w / 2, y + under + (title.isEmpty ? 60 : 76) * u, 42 * u, .semibold, Ink(ink, 0.88 * alpha), room: wide - 70 * u, shadow: clear) }
        let column = (wide - 30 * u) / Double(across), top = y + heading + 34 * u, room = column - 24 * u
        // All the same size, whichever needs the most room.
        let big = rows.map { 66 * u * min(1, room / max(measure($0.value, 66 * u, .heavy), 1)) }.min() ?? 0
        for (i, row) in rows.enumerated() {
            let inRow = i / across == deep - 1 ? rows.count - (deep - 1) * across : across
            let cx = w / 2 + column * (Double(i % across) - Double(inRow - 1) / 2), cy = top + Double(i / across) * line
            write(row.value, cx, cy + 36 * u, max(big, 40 * u), .heavy, Ink(ink, alpha), room: room, shadow: clear)
            write(row.label, cx, cy + 90 * u, 28 * u, .semibold, Ink(ink, 0.76 * alpha), room: room, shadow: clear)
        }
    }

    /// The flag and name of a country, just after its border.
    private mutating func countryCard() {
        guard s.countryCards, time < board.travelEnd + 0.3 else { return }
        let start = max(s.intro, 0) + 0.1
        guard let e = board.visits.last(where: { max($0.time, start) <= time }) else { return }
        let age = time - max(e.time, start), alpha = smooth(age / 0.3) * smooth((2.4 - age) / 0.4)
        guard alpha > 0.01 else { return }
        let size = 74 * u, top = edge.top + (s.infoPlace == .top && hasPanel ? panelHeight + 40 * u : 0) - (1 - smooth(age / 0.35)) * 40 * u
        let name = local?.country(e.visit.name, code: e.visit.code) ?? e.visit.name
        let string = e.visit.flag.isEmpty ? name : e.visit.flag + "  " + name
        let (text, fitted) = fit(string, size, .heavy, w - 2 * edge.side - 90 * u)
        let wide = max(measure(text, fitted, .heavy), 260 * u) + 90 * u, high = 176 * u
        let paper = s.textLook == .dark || s.textLook == .clear ? Ink(RGB(0x10131A), 0.62) : Ink(.white, 0.94), print = s.textLook == .light ? RGB(0x14171F) : .white
        items.append(.box(x: (w - wide) / 2, y: top, width: wide, height: high, corner: 48 * u, fill: paper.faded(alpha)))
        write(text, w / 2, top + 68 * u, fitted, .heavy, Ink(print, alpha), shadow: false)
        write("Country \(e.number)", w / 2, top + 132 * u, 32 * u, .semibold, Ink(print, 0.75 * alpha), shadow: false)
    }

    /// Apple asks for its maps to be credited wherever they're shown. Dark on a light map and light on a dark one, as Apple does it.
    private mutating func credit() {
        let shaded = items.contains { if case .shade(_, let to, let ink) = $0 { to > h * 0.9 && ink.alpha > 0.2 } else { false } }
        let onLight = !shaded && (s.mapStyle == .standard || s.mapStyle == .muted) && !s.dark && view.farOut < 0.3
        items.append(.logo(x: 24 * u, y: h - 32 * u, height: 32 * u, ink: onLight ? Ink(RGB(0x4A4A4E), 0.92) : Ink(.white, 0.92), shadow: !onLight))
    }
}

extension VideoText {
    /// "3 h 05 min"
    static func span(_ seconds: Double) -> String {
        let m = Int((seconds / 60).rounded())
        return m < 60 ? "\(m) min" : "\(m / 60) h " + String(format: "%02d", m % 60)
    }
}
