/// Finds a logo along the bottom of a picture that's otherwise one flat colour.
enum LogoCutter {
    struct Mark: Equatable {
        let width, height: Int
        /// How much of the logo covers each pixel, row by row.
        let alpha: [UInt8]
    }

    /// `pixels` are 32-bit, `scale` of them to a point. Of several things written there, takes the tallest, as the logo is
    /// taller than the small print. Nil if nothing looks like a logo.
    static func find(_ pixels: UnsafePointer<UInt8>, width: Int, height: Int, row: Int, scale: Double) -> Mark? {
        let top = max(0, height - Int(44 * scale))
        var counts: [UInt32: Int] = [:]
        func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) {
            let p = y * row + x * 4
            return (Int(pixels[p]), Int(pixels[p + 1]), Int(pixels[p + 2]))
        }
        for y in top..<height { for x in 0..<width { let (a, b, c) = pixel(x, y); counts[UInt32(a) << 16 | UInt32(b) << 8 | UInt32(c), default: 0] += 1 } }
        guard let common = counts.max(by: { $0.value < $1.value })?.key else { return nil }
        let back = (Int(common >> 16), Int(common >> 8 & 255), Int(common & 255))
        func ink(_ x: Int, _ y: Int) -> Int {
            let (a, b, c) = pixel(x, y)
            return max(abs(a - back.0), abs(b - back.1), abs(c - back.2))
        }
        let least = 36
        var parts: [(left: Int, right: Int, top: Int, bottom: Int)] = []
        for x in 0..<width {
            let rows = (top..<height).filter { ink(x, $0) > least }
            guard let first = rows.first, let last = rows.last else { continue }
            // Letters stand close together; the small print is a good step away.
            if let p = parts.last, Double(x - p.right) <= 6 * scale {
                parts[parts.count - 1] = (p.left, x, min(p.top, first), max(p.bottom, last))
            } else { parts.append((x, x, first, last)) }
        }
        guard let tallest = parts.map({ $0.bottom - $0.top + 1 }).max(), let p = parts.first(where: { Double($0.bottom - $0.top + 1) >= 0.9 * Double(tallest) }) else { return nil }
        let w = p.right - p.left + 1, h = p.bottom - p.top + 1
        guard Double(h) > 7 * scale, Double(h) < 32 * scale, (2.4...5.6).contains(Double(w) / Double(h)) else { return nil }
        // A pixel more on each side keeps the soft edges.
        let left = max(p.left - 1, 0), right = min(p.right + 1, width - 1), up = max(p.top - 1, 0), down = min(p.bottom + 1, height - 1)
        var values: [Int] = []
        for y in up...down { for x in left...right { values.append(ink(x, y)) } }
        let full = max(values.sorted()[values.count - 1 - values.count / 20], least)
        return Mark(width: right - left + 1, height: down - up + 1, alpha: values.map { UInt8(min($0 * 255 / full, 255)) })
    }
}
