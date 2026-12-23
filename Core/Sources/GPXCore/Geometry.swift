import Foundation

enum Geo {
    /// Width of the world in map points: the same flat projection MapKit uses.
    static let world = 268_435_456.0

    static func project(_ lat: Double, _ lon: Double) -> (x: Double, y: Double) {
        let s = min(max(sin(lat * .pi / 180), -0.9999), 0.9999)
        return ((lon + 180) / 360 * world, (0.5 - log((1 + s) / (1 - s)) / (4 * .pi)) * world)
    }

    static func unproject(_ x: Double, _ y: Double) -> (lat: Double, lon: Double) {
        let n = .pi * (1 - 2 * y / world)
        return (atan(sinh(n)) * 180 / .pi, x / world * 360 - 180)
    }

    /// Metres, on a sphere.
    static func distance(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let r = Double.pi / 180
        let a = pow(sin((lat2 - lat1) * r / 2), 2) + cos(lat1 * r) * cos(lat2 * r) * pow(sin((lon2 - lon1) * r / 2), 2)
        return 2 * 6_371_008.8 * asin(min(1, a.squareRoot()))
    }
}

struct Box: Equatable, Sendable {
    var minX, minY, maxX, maxY: Double

    static let empty = Box(minX: .infinity, minY: .infinity, maxX: -.infinity, maxY: -.infinity)
    var isEmpty: Bool { minX > maxX }

    mutating func add(_ x: Double, _ y: Double) {
        minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
    }
    mutating func add(_ b: Box) {
        minX = min(minX, b.minX); maxX = max(maxX, b.maxX); minY = min(minY, b.minY); maxY = max(maxY, b.maxY)
    }
    func outset(_ d: Double) -> Box { Box(minX: minX - d, minY: minY - d, maxX: maxX + d, maxY: maxY + d) }
    func intersects(_ b: Box) -> Bool { minX <= b.maxX && b.minX <= maxX && minY <= b.maxY && b.minY <= maxY }
    func contains(_ x: Double, _ y: Double) -> Bool { x >= minX && x <= maxX && y >= minY && y <= maxY }

    /// The part of a line inside the box, or nil.
    func clip(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) -> (Double, Double, Double, Double)? {
        if contains(x0, y0), contains(x1, y1) { return (x0, y0, x1, y1) }
        var t0 = 0.0, t1 = 1.0
        let dx = x1 - x0, dy = y1 - y0
        for (p, q) in [(-dx, x0 - minX), (dx, maxX - x0), (-dy, y0 - minY), (dy, maxY - y0)] {
            if p == 0 { if q < 0 { return nil } else { continue } }
            let r = q / p
            if p < 0 { if r > t1 { return nil }; t0 = max(t0, r) } else { if r < t0 { return nil }; t1 = min(t1, r) }
        }
        return t0 > t1 ? nil : (x0 + t0 * dx, y0 + t0 * dy, x0 + t1 * dx, y0 + t1 * dy)
    }
}

/// A list's points on the flat map, in blocks with bounding boxes, so drawing and tapping
/// skip whatever isn't nearby.
struct ListGeometry: Sendable {
    static let block = 128

    let isLine: Bool
    private(set) var xs: [Double] = []
    private(set) var ys: [Double] = []
    /// Waypoints that repeat a track point: not drawn and not tappable.
    private(set) var hidden: [Bool] = []
    /// Block k covers points k·128 … (k+1)·128, both included, so every line piece is inside one block.
    private(set) var boxes: [Box] = []
    private(set) var bounds = Box.empty
    /// Average distance between neighbouring points in each block: tells whether dots would run together.
    private(set) var steps: [Double] = []

    init(_ list: PointList) {
        isLine = list.isLine
        let n = list.points.count
        xs.reserveCapacity(n); ys.reserveCapacity(n); hidden.reserveCapacity(n)
        for p in list.points {
            let (x, y) = Geo.project(p.lat, p.lon)
            xs.append(x); ys.append(y)
            let copy = p.flags.contains(.linkedCopy)
            hidden.append(copy)
            if !copy { bounds.add(x, y) }
        }
        var lo = 0
        while lo < n {
            let hi = min(lo + Self.block, n - 1)
            var box = Box.empty
            var length = 0.0
            for i in lo...hi {
                if i > lo { length += hypot(xs[i] - xs[i - 1], ys[i] - ys[i - 1]) }
                box.add(xs[i], ys[i])
                // A line that crosses the date line is drawn off both edges of the map.
                if isLine, i > lo, abs(xs[i] - xs[i - 1]) > Geo.world / 2 { box.minX = 0; box.maxX = Geo.world }
            }
            boxes.append(box)
            steps.append(isLine && hi > lo ? length / Double(hi - lo) : .infinity)
            lo += Self.block
        }
    }

    var count: Int { xs.count }

    private func pointRange(_ block: Int) -> Range<Int> { block * Self.block..<min((block + 1) * Self.block, count) }

    func nearestPoint(_ x: Double, _ y: Double, within r: Double) -> (index: Int, distance: Double)? {
        let area = Box(minX: x - r, minY: y - r, maxX: x + r, maxY: y + r)
        var best = r * r, found = -1
        for (k, box) in boxes.enumerated() where box.intersects(area) {
            for i in pointRange(k) where !hidden[i] {
                let dx = xs[i] - x, dy = ys[i] - y, d = dx * dx + dy * dy
                if d <= best { best = d; found = i }
            }
        }
        return found < 0 ? nil : (found, best.squareRoot())
    }

    /// The closest place on the line. `index` is where a point added there would go.
    func nearestPlaceOnLine(_ x: Double, _ y: Double, within r: Double)
        -> (index: Int, x: Double, y: Double, distance: Double)? {
        guard isLine else { return nil }
        let area = Box(minX: x - r, minY: y - r, maxX: x + r, maxY: y + r)
        var best = r * r
        var found: (Int, Double, Double)?
        for (k, box) in boxes.enumerated() where box.intersects(area) {
            for i in pointRange(k) where i + 1 < count {
                let dx = xs[i + 1] - xs[i], dy = ys[i + 1] - ys[i]
                if abs(dx) > Geo.world / 2 { continue }
                let len = dx * dx + dy * dy
                let t = len > 0 ? min(max(((x - xs[i]) * dx + (y - ys[i]) * dy) / len, 0), 1) : 0
                let px = xs[i] + t * dx, py = ys[i] + t * dy
                let d = (px - x) * (px - x) + (py - y) * (py - y)
                if d <= best { best = d; found = (i + 1, px, py) }
            }
        }
        return found.map { ($0.0, $0.1, $0.2, best.squareRoot()) }
    }

    func points(in area: Box) -> [Int] {
        var out: [Int] = []
        for (k, box) in boxes.enumerated() where box.intersects(area) {
            for i in pointRange(k) where !hidden[i] && area.contains(xs[i], ys[i]) { out.append(i) }
        }
        return out
    }

    /// Walks the visible part of the line, leaving out points closer than `spacing` to the last one drawn.
    func walkLine(in area: Box, spacing: Double, move: (Double, Double) -> Void, line: (Double, Double) -> Void) {
        guard isLine else { return }
        var penX = Double.nan, penY = Double.nan
        func draw(_ x0: Double, _ y0: Double, _ x1: Double, _ y1: Double) {
            guard let c = area.clip(x0, y0, x1, y1) else { return }
            if c.0 != penX || c.1 != penY { move(c.0, c.1) }
            line(c.2, c.3)
            penX = c.2; penY = c.3
        }
        for (k, box) in boxes.enumerated() where box.intersects(area) {
            let lo = k * Self.block, hi = min(lo + Self.block, count - 1)
            var x = xs[lo], y = ys[lo]
            var i = lo + 1
            while i <= hi {
                let nx = xs[i], ny = ys[i]
                if i < hi, abs(nx - x) < spacing, abs(ny - y) < spacing { i += 1; continue }
                let dx = nx - x
                if abs(dx) > Geo.world / 2 {
                    let shift = dx > 0 ? -Geo.world : Geo.world
                    draw(x, y, nx + shift, ny)
                    draw(x - shift, y, nx, ny)
                } else {
                    draw(x, y, nx, ny)
                }
                x = nx; y = ny
                i += 1
            }
        }
    }

    /// Visible points, leaving out any closer than `spacing` to the last one given, and whole blocks
    /// whose points are on average closer together than `minStep`.
    func walkPoints(in area: Box, spacing: Double, minStep: Double = 0, _ body: (Int, Double, Double) -> Void) {
        var x = -Double.infinity, y = -Double.infinity
        for (k, box) in boxes.enumerated() where steps[k] >= minStep && box.intersects(area) {
            for i in pointRange(k) where !hidden[i] && area.contains(xs[i], ys[i]) {
                if abs(xs[i] - x) < spacing, abs(ys[i] - y) < spacing { continue }
                x = xs[i]; y = ys[i]
                body(i, x, y)
            }
        }
    }
}
