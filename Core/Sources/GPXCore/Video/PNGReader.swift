import Foundation

/// Reads the pixels of an 8-bit PNG exactly as stored. Height tiles keep numbers in their colours, and the system's
/// image code may adjust colours on the way.
enum PNGReader {
    struct Image {
        let width, height, channels: Int
        let pixels: [UInt8]
    }

    static func read(_ data: Data) -> Image? {
        let b = [UInt8](data)
        guard b.count > 33, b.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return nil }
        func number(_ i: Int) -> Int { Int(b[i]) << 24 | Int(b[i + 1]) << 16 | Int(b[i + 2]) << 8 | Int(b[i + 3]) }
        let width = number(16), height = number(20)
        let channels = [2: 3, 6: 4][Int(b[25])] ?? 0
        guard channels > 0, b[24] == 8, b[28] == 0, (1...4096).contains(width), (1...4096).contains(height) else { return nil }
        var packed: [UInt8] = []
        var i = 8
        while i + 12 <= b.count {
            let n = number(i)
            guard n >= 0, i + 12 + n <= b.count else { return nil }
            if b[i + 4] == 0x49, b[i + 5] == 0x44, b[i + 6] == 0x41, b[i + 7] == 0x54 { packed += b[i + 8..<i + 8 + n] }
            i += 12 + n
        }
        let row = width * channels
        guard let raw = Inflate.run(packed, skip: 2, expected: (row + 1) * height), raw.count == (row + 1) * height else { return nil }

        var out = [UInt8](repeating: 0, count: row * height)
        for y in 0..<height {
            let filter = raw[y * (row + 1)], from = y * (row + 1) + 1, to = y * row
            for x in 0..<row {
                let left = x >= channels ? Int(out[to + x - channels]) : 0
                let up = y > 0 ? Int(out[to + x - row]) : 0
                let add: Int
                switch filter {
                case 0: add = 0
                case 1: add = left
                case 2: add = up
                case 3: add = (left + up) / 2
                case 4:
                    let corner = x >= channels && y > 0 ? Int(out[to + x - row - channels]) : 0
                    let p = left + up - corner, a = abs(p - left), b = abs(p - up), c = abs(p - corner)
                    add = a <= b && a <= c ? left : b <= c ? up : corner
                default: return nil
                }
                out[to + x] = UInt8(truncatingIfNeeded: Int(raw[from + x]) + add)
            }
        }
        return Image(width: width, height: height, channels: channels, pixels: out)
    }
}

/// Unpacks deflate, the compression inside PNG.
enum Inflate {
    private struct Codes {
        /// How many codes there are of each length, and the symbols in order of their codes.
        var counts = [Int](repeating: 0, count: 16)
        var symbols: [Int] = []

        init(_ lengths: ArraySlice<Int>) {
            for l in lengths { counts[l] += 1 }
            counts[0] = 0
            for length in 1...15 { for (s, l) in lengths.enumerated() where l == length { symbols.append(s) } }
        }
    }

    private static let lengthBase = [3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258]
    private static let lengthExtra = [0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0]
    private static let distanceBase = [1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097,
                                       6145, 8193, 12289, 16385, 24577]
    private static let distanceExtra = [0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13]
    private static let order = [16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15]

    /// Nil if the data is damaged. Never gives back more than `expected` bytes.
    static func run(_ input: [UInt8], skip: Int, expected: Int) -> [UInt8]? {
        input.withUnsafeBufferPointer { b in
            var at = skip, hold: UInt32 = 0, held = 0
            var out: [UInt8] = []
            out.reserveCapacity(expected)
            var failed = false

            func bits(_ n: Int) -> Int {
                while held < n {
                    guard at < b.count else { failed = true; return 0 }
                    hold |= UInt32(b[at]) << UInt32(held)
                    at += 1
                    held += 8
                }
                let v = Int(hold & ((1 << UInt32(n)) - 1))
                hold >>= UInt32(n)
                held -= n
                return v
            }
            func symbol(_ c: Codes) -> Int {
                var code = 0, first = 0, index = 0
                for length in 1...15 {
                    code |= bits(1)
                    if failed { return -1 }
                    let n = c.counts[length]
                    if code - n < first { return c.symbols[index + code - first] }
                    index += n
                    first = (first + n) << 1
                    code <<= 1
                }
                failed = true
                return -1
            }

            var last = false
            while !last {
                last = bits(1) == 1
                let kind = bits(2)
                if failed { return nil }
                if kind == 0 {
                    hold = 0
                    held = 0
                    guard at + 4 <= b.count else { return nil }
                    let n = Int(b[at]) | Int(b[at + 1]) << 8
                    at += 4
                    guard at + n <= b.count, out.count + n <= expected else { return nil }
                    out.append(contentsOf: b[at..<at + n])
                    at += n
                    continue
                }
                var literals: Codes, distances: Codes
                if kind == 1 {
                    let l = [Int](repeating: 8, count: 144) + [Int](repeating: 9, count: 112) + [Int](repeating: 7, count: 24) + [Int](repeating: 8, count: 8)
                    literals = Codes(l[...])
                    distances = Codes([Int](repeating: 5, count: 30)[...])
                } else if kind == 2 {
                    let nl = bits(5) + 257, nd = bits(5) + 1, nc = bits(4) + 4
                    var lengths = [Int](repeating: 0, count: 19)
                    for i in 0..<nc { lengths[order[i]] = bits(3) }
                    if failed { return nil }
                    let codes = Codes(lengths[...])
                    lengths = []
                    while lengths.count < nl + nd {
                        let s = symbol(codes)
                        if failed { return nil }
                        if s < 16 { lengths.append(s); continue }
                        if s == 16, lengths.isEmpty { return nil }
                        let value = s == 16 ? lengths[lengths.count - 1] : 0
                        let n = s == 16 ? 3 + bits(2) : s == 17 ? 3 + bits(3) : 11 + bits(7)
                        lengths += [Int](repeating: value, count: n)
                    }
                    guard !failed, lengths.count == nl + nd else { return nil }
                    literals = Codes(lengths[..<nl])
                    distances = Codes(Array(lengths[nl...])[...])
                } else {
                    return nil
                }
                while true {
                    let s = symbol(literals)
                    if failed { return nil }
                    if s < 256 {
                        guard out.count < expected else { return nil }
                        out.append(UInt8(s))
                        continue
                    }
                    if s == 256 { break }
                    guard s - 257 < lengthBase.count else { return nil }
                    let n = lengthBase[s - 257] + bits(lengthExtra[s - 257])
                    let d = symbol(distances)
                    guard !failed, d < distanceBase.count else { return nil }
                    let back = distanceBase[d] + bits(distanceExtra[d])
                    guard !failed, back <= out.count, out.count + n <= expected else { return nil }
                    let from = out.count - back
                    for k in 0..<n { out.append(out[from + k]) }
                }
            }
            return out
        }
    }
}
