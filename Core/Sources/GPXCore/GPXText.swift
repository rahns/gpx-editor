import Foundation

enum XMLText {
    static func decode(_ raw: String) -> String {
        var s = raw
        if s.contains("<![CDATA[") {
            s = s.replacingOccurrences(of: "<![CDATA[", with: "").replacingOccurrences(of: "]]>", with: "")
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        s = s.trimmingCharacters(in: .whitespacesAndNewlines)
        guard s.contains("&") else { return s }
        var out = ""
        var rest = s[...]
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            guard let semi = rest[amp...].firstIndex(of: ";") else { out += rest[amp...]; return out }
            let entity = rest[rest.index(after: amp)..<semi]
            switch entity {
            case "amp": out += "&"
            case "lt": out += "<"
            case "gt": out += ">"
            case "quot": out += "\""
            case "apos": out += "'"
            default:
                let code = entity.hasPrefix("#x") ? UInt32(entity.dropFirst(2), radix: 16)
                    : entity.hasPrefix("#") ? UInt32(entity.dropFirst()) : nil
                if let code, let scalar = Unicode.Scalar(code) { out.unicodeScalars.append(scalar) }
                else { out += rest[amp...semi] }
            }
            rest = rest[rest.index(after: semi)...]
        }
        return out + rest
    }

    static func encode(_ s: String) -> String {
        var out = ""
        for u in s.unicodeScalars {
            switch u {
            case "&": out += "&amp;"
            case "<": out += "&lt;"
            case ">": out += "&gt;"
            default:
                // XML 1.0 doesn't allow control characters, not even escaped.
                if u.value >= 0x20 || u == "\t" || u == "\n" { out.unicodeScalars.append(u) }
            }
        }
        return out
    }
}

enum NumberText {
    /// Plain decimal text, never an exponent, without trailing zeros.
    static func format(_ v: Double, decimals: Int) -> String {
        var s = String(format: "%.\(decimals)f", v)
        if s.contains(".") {
            while s.hasSuffix("0") { s.removeLast() }
            if s.hasSuffix(".") { s.removeLast() }
        }
        return s == "-0" ? "0" : s
    }
}

/// ISO 8601 times, read and written by hand: ISO8601DateFormatter is far too slow for 100,000 points.
enum GPXTime {
    static func parse(_ b: UnsafeBufferPointer<UInt8>, _ range: Range<Int>) -> Double? {
        var i = range.lowerBound, end = range.upperBound
        while i < end, GPXScanner.isSpace(b[i]) { i += 1 }
        while end > i, GPXScanner.isSpace(b[end - 1]) { end -= 1 }

        func digits(_ n: Int) -> Int? {
            guard i + n <= end else { return nil }
            var v = 0
            for _ in 0..<n {
                let d = Int(b[i]) - 48
                guard d >= 0, d <= 9 else { return nil }
                v = v * 10 + d
                i += 1
            }
            return v
        }
        func eat(_ c: UInt8) -> Bool {
            guard i < end, b[i] == c else { return false }
            i += 1
            return true
        }

        guard let y = digits(4), eat(0x2D), let mo = digits(2), eat(0x2D), let d = digits(2),
              (1...12).contains(mo), (1...31).contains(d) else { return nil }
        var seconds = Double(days(y, mo, d)) * 86400
        if i == end { return seconds }
        guard eat(0x54) || eat(0x74) || eat(0x20), let h = digits(2), eat(0x3A), let m = digits(2),
              h <= 24, m <= 59 else { return nil }
        seconds += Double(h * 3600 + m * 60)
        if eat(0x3A) {
            guard let s = digits(2), s <= 60 else { return nil }
            seconds += Double(s)
            if eat(0x2E) || eat(0x2C) {
                var value = 0.0, scale = 1.0
                while i < end, b[i] >= 48, b[i] <= 57 {
                    if scale < 1e15 { value = value * 10 + Double(b[i] - 48); scale *= 10 }
                    i += 1
                }
                seconds += value / scale
            }
        }
        if i == end || eat(0x5A) || eat(0x7A) { return i == end ? seconds : nil }
        let sign: Double
        if eat(0x2B) { sign = 1 } else if eat(0x2D) { sign = -1 } else { return nil }
        guard let oh = digits(2) else { return nil }
        _ = eat(0x3A)
        let om = i < end ? digits(2) : 0
        guard let om, i == end else { return nil }
        return seconds - sign * Double(oh * 3600 + om * 60)
    }

    static func parse(_ s: String) -> Double? {
        Array(s.utf8).withUnsafeBufferPointer { parse($0, 0..<$0.count) }
    }

    /// UTC, with milliseconds only when there are any.
    static func format(_ t: Double) -> String {
        let ms = Int((t * 1000).rounded())
        let day = Int((Double(ms) / 86_400_000).rounded(.down))
        let rest = ms - day * 86_400_000
        let (y, m, d) = civil(day)
        let base = String(format: "%04d-%02d-%02dT%02d:%02d:%02d", y, m, d,
                          rest / 3_600_000, rest / 60_000 % 60, rest / 1000 % 60)
        return rest % 1000 == 0 ? base + "Z" : base + String(format: ".%03dZ", rest % 1000)
    }

    /// Days since 1970-01-01 in the Gregorian calendar.
    private static func days(_ year: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        return era * 146_097 + yoe * 365 + yoe / 4 - yoe / 100 + doy - 719_468
    }

    private static func civil(_ z0: Int) -> (Int, Int, Int) {
        let z = z0 + 719_468
        let era = (z >= 0 ? z : z - 146_096) / 146_097
        let doe = z - era * 146_097
        let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100)
        let mp = (5 * doy + 2) / 153
        let m = mp < 10 ? mp + 3 : mp - 9
        return (yoe + era * 400 + (m <= 2 ? 1 : 0), m, doy - (153 * mp + 2) / 5 + 1)
    }
}
