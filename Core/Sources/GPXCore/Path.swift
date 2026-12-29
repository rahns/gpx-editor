import Foundation

/// The way between two points of a line, filled in along a road or trail.
enum Path {
    /// Leaves out points that hardly bend the line: long ways may be a little rougher than short ones.
    static func simplified(_ path: [(lat: Double, lon: Double)]) -> [(lat: Double, lon: Double)] {
        guard path.count > 2 else { return path }
        var length = 0.0
        for i in 1..<path.count { length += Geo.distance(path[i - 1].lat, path[i - 1].lon, path[i].lat, path[i].lon) }
        let reach = min(max(length / 50_000, 2), 30)
        let flat = path.map { Geo.project($0.lat, $0.lon) }
        var keep = [Bool](repeating: false, count: path.count)
        keep[0] = true
        keep[path.count - 1] = true
        var open = [(0, path.count - 1)]
        while let (a, b) = open.popLast() {
            guard b > a + 1 else { continue }
            let dx = flat[b].x - flat[a].x, dy = flat[b].y - flat[a].y, square = dx * dx + dy * dy
            var worst = (0, 0.0)
            for i in a + 1..<b {
                let px = flat[i].x - flat[a].x, py = flat[i].y - flat[a].y
                let f = square > 0 ? min(max((px * dx + py * dy) / square, 0), 1) : 0
                let away = hypot(px - f * dx, py - f * dy) / Geo.mapPointsPerMetre(path[i].lat)
                if away > worst.1 { worst = (i, away) }
            }
            guard worst.1 > reach else { continue }
            keep[worst.0] = true
            open.append((a, worst.0))
            open.append((worst.0, b))
        }
        return path.indices.filter { keep[$0] }.map { path[$0] }
    }

    /// What filling in a way did to the places of the other points in the list.
    struct Change: Equatable {
        let list: Int
        /// Where the ends were before.
        let from: Int, to: Int
        let ids: Range<UInt32>

        /// Where the point that was at `i` is now; nil if it made way.
        func moved(_ i: Int) -> Int? { i <= from ? i : i >= to ? i + ids.count - (to - from - 1) : nil }
    }
}

extension GPXDocument {
    /// The nearest points before and after `index` that aren't in `skipping`.
    func neighbours(of index: Int, in l: Int, skipping: Set<UInt32>) -> (before: Int?, after: Int?) {
        let p = lists[l].points
        var before = index - 1, after = index + 1
        while before >= 0, skipping.contains(p[before].id) { before -= 1 }
        while after < p.count, skipping.contains(p[after].id) { after += 1 }
        return (before >= 0 ? before : nil, after < p.count ? after : nil)
    }

    /// Where the points with these ids are, if they're in the same line in this order.
    func stretch(_ from: UInt32, _ to: UInt32) -> (list: Int, from: Int, to: Int)? {
        for l in lists.indices where lists[l].isLine {
            guard let b = lists[l].points.lastIndex(where: { $0.id == to }) else { continue }
            guard let a = lists[l].points[..<b].lastIndex(where: { $0.id == from }) else { return nil }
            return (l, a, b)
        }
        return nil
    }
}
