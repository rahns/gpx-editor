import Foundation

extension GPXDocument {
    /// The file as it now stands. Untouched points and everything around them are copied byte for byte.
    func serialized() throws -> [UInt8] {
        var out: [UInt8] = []
        out.reserveCapacity(source.count + 4096)
        try source.withUnsafeBufferPointer { b in
            let scanner = GPXScanner(b: b)
            for piece in pieces {
                switch piece {
                case .raw(let r): out.append(contentsOf: b[r])
                case .list(let l): try write(lists[l], scanner, into: &out)
                }
            }
        }
        return out
    }

    private func write(_ list: PointList, _ s: GPXScanner, into out: inout [UInt8]) throws {
        // New points take the indentation of the point before them.
        let firstOriginal = list.points.first { !$0.isNew }
        var indent = firstOriginal.map { whitespace(s, Int($0.gap)..<Int($0.start)) } ?? Array("\n      ".utf8)
        // Neighbouring untouched points are copied in one go.
        var run = 0..<0
        for p in list.points {
            if !p.isNew, p.flags.isDisjoint(with: .anyChange) {
                if run.upperBound == Int(p.gap), !run.isEmpty {
                    run = run.lowerBound..<Int(p.end)
                } else {
                    out.append(contentsOf: s.b[run])
                    run = Int(p.gap)..<Int(p.end)
                }
                continue
            }
            if !run.isEmpty {
                out.append(contentsOf: s.b[run])
                run = 0..<0
            }
            if p.isNew {
                out.append(contentsOf: indent)
                out.append(contentsOf: newElement(p, tag: list.tag).utf8)
            } else {
                out.append(contentsOf: s.b[Int(p.gap)..<Int(p.start)])
                indent = whitespace(s, Int(p.gap)..<Int(p.start))
                try patch(p, tag: list.tag, s, into: &out)
            }
        }
        out.append(contentsOf: s.b[run])
    }

    private func whitespace(_ s: GPXScanner, _ r: Range<Int>) -> [UInt8] {
        s.b[r].allSatisfy(GPXScanner.isSpace) ? Array(s.b[r]) : []
    }

    private func child(_ name: String, _ value: String, tag: String) -> String {
        let prefix = tag.lastIndex(of: ":").map { String(tag[...$0]) } ?? ""
        return "<\(prefix)\(name)>\(value)</\(prefix)\(name)>"
    }

    private func newElement(_ p: GPXPoint, tag: String) -> String {
        var s = "<\(tag) lat=\"\(Self.coordinate(p.lat))\" lon=\"\(Self.coordinate(p.lon))\">"
        if !p.elevation.isNaN { s += child("ele", NumberText.format(p.elevation, decimals: 3), tag: tag) }
        if !p.time.isNaN { s += child("time", GPXTime.format(p.time), tag: tag) }
        if let name = names[p.id] { s += child("name", XMLText.encode(name), tag: tag) }
        return s + "</\(tag)>"
    }

    /// Copies an edited point, replacing only the values that changed.
    private func patch(_ p: GPXPoint, tag: String, _ s: GPXScanner, into out: inout [UInt8]) throws {
        guard let open = try s.nextTag(from: Int(p.start)) else { throw GPXError.truncated }
        let at = try s.layout(of: open)
        var cuts: [(range: Range<Int>, text: String)] = []
        if p.flags.contains(.coordinateChanged), let lat = at.lat, let lon = at.lon {
            cuts.append((lat, Self.coordinate(p.lat)))
            cuts.append((lon, Self.coordinate(p.lon)))
            if lon.lowerBound < lat.lowerBound { cuts.swapAt(0, 1) }
        }
        if at.selfClosing {
            // `<trkpt …/>` has nowhere to put children, so it's opened up.
            var body = ""
            if p.flags.contains(.elevationChanged), !p.elevation.isNaN {
                body += child("ele", NumberText.format(p.elevation, decimals: 3), tag: tag)
            }
            if p.flags.contains(.timeChanged), !p.time.isNaN { body += child("time", GPXTime.format(p.time), tag: tag) }
            if p.flags.contains(.nameChanged), let n = names[p.id] { body += child("name", XMLText.encode(n), tag: tag) }
            if !body.isEmpty { cuts.append((at.end - 2..<at.end, ">\(body)</\(tag)>")) }
        } else {
            var children: [(range: Range<Int>, text: String)] = []
            if p.flags.contains(.elevationChanged) {
                let text = p.elevation.isNaN ? "" : child("ele", NumberText.format(p.elevation, decimals: 3), tag: tag)
                children.append((at.elevation ?? at.openEnd..<at.openEnd, text))
            }
            if p.flags.contains(.timeChanged) {
                let after = at.elevation?.upperBound ?? at.openEnd
                let text = p.time.isNaN ? "" : child("time", GPXTime.format(p.time), tag: tag)
                children.append((at.time ?? after..<after, text))
            }
            if p.flags.contains(.nameChanged) {
                let text = names[p.id].map { child("name", XMLText.encode($0), tag: tag) } ?? ""
                children.append((at.name ?? at.beforeName..<at.beforeName, text))
            }
            // Stable order: children added at the same spot stay ele, time, name.
            cuts += children.enumerated().sorted {
                ($0.element.range.lowerBound, $0.element.range.upperBound, $0.offset)
                    < ($1.element.range.lowerBound, $1.element.range.upperBound, $1.offset)
            }.map(\.element)
        }
        var i = Int(p.start)
        for cut in cuts {
            out.append(contentsOf: s.b[i..<cut.range.lowerBound])
            out.append(contentsOf: cut.text.utf8)
            i = cut.range.upperBound
        }
        out.append(contentsOf: s.b[i..<at.end])
    }

    static func coordinate(_ v: Double) -> String { NumberText.format(v, decimals: 10) }
}
