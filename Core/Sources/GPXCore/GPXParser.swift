import Foundation

/// Byte positions of the parts of one point element.
struct PointLayout {
    var lat: Range<Int>?
    var lon: Range<Int>?
    /// Just past the `>` of the opening tag.
    var openEnd = 0
    var selfClosing = false
    var elevation: Range<Int>?
    var elevationText: Range<Int>?
    var time: Range<Int>?
    var timeText: Range<Int>?
    var name: Range<Int>?
    var nameText: Range<Int>?
    /// End of the last child that the GPX schema puts before `name`.
    var beforeName = 0
    var end = 0
}

/// Reads GPX straight from its bytes. A general XML parser would drop the byte positions that
/// lossless saving needs, and is many times slower on big files.
struct GPXScanner {
    let b: UnsafeBufferPointer<UInt8>

    struct Tag {
        var start = 0
        var end = 0
        /// Whole name, with prefix.
        var name = 0..<0
        /// Name without the prefix.
        var local = 0..<0
        var closing = false
        var selfClosing = false
    }

    /// The next real tag at or after `from`, stepping over comments, CDATA and declarations. Nil at the end.
    func nextTag(from: Int) throws -> Tag? {
        var i = from
        let n = b.count
        while i < n {
            guard let hit = memchr(b.baseAddress! + i, 0x3C, n - i) else { return nil }
            i = b.baseAddress!.distance(to: hit.assumingMemoryBound(to: UInt8.self))
            guard i + 1 < n else { throw GPXError.truncated }
            let c = b[i + 1]
            if c == 0x21 {  // !
                if has("<!--", at: i) { i = try skip(past: "-->", from: i + 4); continue }
                if has("<![CDATA[", at: i) { i = try skip(past: "]]>", from: i + 9); continue }
                i = try skip(past: ">", from: i); continue
            }
            if c == 0x3F { i = try skip(past: "?>", from: i); continue }
            return try tag(at: i)
        }
        return nil
    }

    private func tag(at start: Int) throws -> Tag {
        var t = Tag()
        t.start = start
        var i = start + 1
        let n = b.count
        if i < n, b[i] == 0x2F { t.closing = true; i += 1 }
        let nameStart = i
        var localStart = i
        while i < n, !Self.isSpace(b[i]), b[i] != 0x3E, b[i] != 0x2F {
            if b[i] == 0x3A { localStart = i + 1 }
            i += 1
        }
        t.name = nameStart..<i
        t.local = min(localStart, i)..<i
        // Find the closing bracket; one inside a quoted value doesn't count.
        var quote: UInt8 = 0
        while i < n {
            let c = b[i]
            if quote != 0 { if c == quote { quote = 0 } }
            else if c == 0x22 || c == 0x27 { quote = c }
            else if c == 0x3E { break }
            i += 1
        }
        guard i < n, !t.name.isEmpty else { throw GPXError.truncated }
        t.selfClosing = !t.closing && b[i - 1] == 0x2F
        t.end = i + 1
        return t
    }

    /// Reads the point element whose opening tag is `open`.
    func layout(of open: Tag) throws -> PointLayout {
        var p = PointLayout()
        p.openEnd = open.end
        p.beforeName = open.end
        p.selfClosing = open.selfClosing
        readCoordinates(open, into: &p)
        if open.selfClosing { p.end = open.end; return p }

        var depth = 0
        var i = open.end
        var child = Tag()
        while let t = try nextTag(from: i) {
            i = t.end
            if t.closing {
                if depth == 0 {
                    guard same(t.name, open.name) else { throw GPXError.truncated }
                    p.end = t.end
                    return p
                }
                depth -= 1
                if depth == 0 { record(child.local, child.start..<t.end, child.end..<t.start, into: &p) }
            } else if t.selfClosing {
                if depth == 0 { record(t.local, t.start..<t.end, t.end..<t.end, into: &p) }
            } else {
                if depth == 0 { child = t }
                depth += 1
            }
        }
        throw GPXError.truncated
    }

    private func record(_ name: Range<Int>, _ whole: Range<Int>, _ text: Range<Int>, into p: inout PointLayout) {
        if equal(name, "ele") {
            if p.elevation == nil { p.elevation = whole; p.elevationText = text }
            p.beforeName = whole.upperBound
        } else if equal(name, "time") {
            if p.time == nil { p.time = whole; p.timeText = text }
            p.beforeName = whole.upperBound
        } else if equal(name, "name") {
            if p.name == nil { p.name = whole; p.nameText = text }
        } else if equal(name, "magvar") || equal(name, "geoidheight") {
            p.beforeName = whole.upperBound
        }
    }

    private func readCoordinates(_ t: Tag, into p: inout PointLayout) {
        var i = t.name.upperBound
        while i < t.end {
            while i < t.end, Self.isSpace(b[i]) { i += 1 }
            let key = i
            while i < t.end, b[i] != 0x3D, !Self.isSpace(b[i]), b[i] != 0x3E { i += 1 }
            let keyRange = key..<i
            while i < t.end, b[i] != 0x22, b[i] != 0x27 { i += 1 }
            guard i < t.end else { return }
            let quote = b[i]
            i += 1
            let value = i
            while i < t.end, b[i] != quote { i += 1 }
            if equal(keyRange, "lat") { p.lat = value..<i } else if equal(keyRange, "lon") { p.lon = value..<i }
            i += 1
        }
    }

    // MARK: Values

    /// A plain decimal number filling the whole range, apart from spaces around it.
    func number(_ r: Range<Int>?) -> Double? {
        guard let r else { return nil }
        var lo = r.lowerBound, hi = r.upperBound
        while lo < hi, Self.isSpace(b[lo]) { lo += 1 }
        while hi > lo, Self.isSpace(b[hi - 1]) { hi -= 1 }
        guard lo < hi, hi - lo < 64 else { return nil }
        // strtod also takes hex, "nan" and "inf"; none of those belong in GPX.
        for i in lo..<hi {
            let c = b[i]
            guard (c >= 0x30 && c <= 0x39) || c == 0x2E || c == 0x2D || c == 0x2B || c == 0x65 || c == 0x45 else { return nil }
        }
        // Safe without a terminator: the byte after a value is always a quote or `<`.
        let start = UnsafeRawPointer(b.baseAddress! + lo).assumingMemoryBound(to: CChar.self)
        var stop: UnsafeMutablePointer<CChar>?
        let v = strtod(start, &stop)
        guard let stop, UnsafePointer(stop) - start == hi - lo, v.isFinite else { return nil }
        return v
    }

    func string(_ r: Range<Int>) -> String { String(decoding: b[r], as: UTF8.self) }

    // MARK: Bytes

    static func isSpace(_ c: UInt8) -> Bool { c == 0x20 || c == 0x0A || c == 0x0D || c == 0x09 }

    func equal(_ r: Range<Int>, _ s: StaticString) -> Bool {
        r.count == s.utf8CodeUnitCount && memcmp(b.baseAddress! + r.lowerBound, s.utf8Start, r.count) == 0
    }

    private func same(_ x: Range<Int>, _ y: Range<Int>) -> Bool {
        x.count == y.count && memcmp(b.baseAddress! + x.lowerBound, b.baseAddress! + y.lowerBound, x.count) == 0
    }

    private func has(_ s: StaticString, at i: Int) -> Bool {
        i + s.utf8CodeUnitCount <= b.count && memcmp(b.baseAddress! + i, s.utf8Start, s.utf8CodeUnitCount) == 0
    }

    private func skip(past s: StaticString, from: Int) throws -> Int {
        var i = from
        let last = b.count - s.utf8CodeUnitCount
        while i <= last {
            if b[i] == s.utf8Start[0], has(s, at: i) { return i + s.utf8CodeUnitCount }
            i += 1
        }
        throw GPXError.truncated
    }
}

extension GPXDocument {
    /// `allowingEmpty` is for the app's own files: a new project has a track without points.
    init(data: Data, allowingEmpty: Bool = false) throws { try self.init(bytes: [UInt8](data), allowingEmpty: allowingEmpty) }

    init(bytes: [UInt8], allowingEmpty: Bool = false) throws {
        guard !bytes.isEmpty else { throw GPXError.empty }
        guard bytes.count < Int(Int32.max) else { throw GPXError.tooLarge }
        if bytes.starts(with: [0xFF, 0xFE]) || bytes.starts(with: [0xFE, 0xFF]) { throw GPXError.encoding }
        let head = String(decoding: bytes.prefix(200), as: UTF8.self).lowercased()
        if let r = head.range(of: "encoding=") {
            let declared = head[r.upperBound...].dropFirst().prefix { $0 != "\"" && $0 != "'" }
            guard ["utf-8", "utf8", "us-ascii", "ascii"].contains(String(declared)) else { throw GPXError.encoding }
        }

        var lists: [PointList] = []
        var spans: [Range<Int>] = []
        var names: [UInt32: String] = [:]
        var nextID: UInt32 = 0
        /// The first track segment, in case no points turn up anywhere.
        var segmentStart: (at: Int, tag: String, title: String)?

        try bytes.withUnsafeBufferPointer { buffer in
            let s = GPXScanner(b: buffer)
            var current = -1
            var i = 0
            var sawRoot = false, closedRoot = false
            var trackCount = 0, routeCount = 0, segment = 0
            var inTrack = false, inRoute = false
            var title = ""
            var depth = 0

            while let t = try s.nextTag(from: i) {
                i = t.end
                if !sawRoot {
                    guard !t.closing, s.equal(t.local, "gpx") else { throw GPXError.notGPX }
                    sawRoot = true
                    if t.selfClosing { closedRoot = true }
                    continue
                }
                let kind: PointList.Kind? =
                    t.closing ? nil
                    : inTrack && s.equal(t.local, "trkpt") ? .track
                    : inRoute && s.equal(t.local, "rtept") ? .route
                    : depth == 0 && s.equal(t.local, "wpt") ? .waypoints : nil

                guard let kind else {
                    current = -1
                    if t.closing {
                        if depth == 0 {
                            guard s.equal(t.local, "gpx") else { throw GPXError.truncated }
                            closedRoot = true
                            break
                        }
                        depth -= 1
                        if s.equal(t.local, "trk") { inTrack = false } else if s.equal(t.local, "rte") { inRoute = false }
                    } else if !t.selfClosing {
                        if s.equal(t.local, "trk") {
                            inTrack = true; trackCount += 1; segment = 0; title = "Track \(trackCount)"
                        } else if s.equal(t.local, "rte") {
                            inRoute = true; routeCount += 1; title = "Route \(routeCount)"
                        } else if s.equal(t.local, "trkseg") {
                            segment += 1
                            if inTrack, segmentStart == nil {
                                let prefix = s.string(t.name.lowerBound..<t.local.lowerBound)
                                segmentStart = (t.end, prefix + "trkpt", title)
                            }
                        } else if depth == 1, inTrack || inRoute, s.equal(t.local, "name"),
                                  let close = try s.nextTag(from: t.end), close.closing {
                            let text = XMLText.decode(s.string(t.end..<close.start))
                            if !text.isEmpty { title = text }
                        }
                        depth += 1
                    }
                    continue
                }

                let p = try s.layout(of: t)
                i = p.end
                guard let lat = s.number(p.lat), let lon = s.number(p.lon), abs(lat) <= 90, abs(lon) <= 180 else {
                    throw GPXError.badCoordinate(Int(nextID) + 1)
                }
                if current < 0 {
                    // The first point's gap is the whitespace in front of it.
                    var gap = t.start
                    while gap > 0, GPXScanner.isSpace(buffer[gap - 1]) { gap -= 1 }
                    let listTitle = kind == .waypoints ? "Waypoints" : segment > 1 ? "\(title), part \(segment)" : title
                    current = lists.count
                    lists.append(PointList(kind: kind, tag: s.string(t.name), title: listTitle, points: []))
                    spans.append(gap..<gap)
                }
                var point = GPXPoint(id: nextID, lat: lat, lon: lon)
                point.elevation = s.number(p.elevationText) ?? .nan
                if let r = p.timeText { point.time = GPXTime.parse(buffer, r) ?? .nan }
                if let r = p.nameText {
                    let text = XMLText.decode(s.string(r))
                    if !text.isEmpty { names[nextID] = text }
                }
                point.gap = Int32(spans[current].upperBound)
                point.start = Int32(t.start)
                point.end = Int32(p.end)
                nextID += 1
                lists[current].points.append(point)
                spans[current] = spans[current].lowerBound..<p.end
            }
            guard sawRoot else { throw GPXError.notGPX }
            guard closedRoot else { throw GPXError.truncated }
        }
        if nextID == 0 {
            guard allowingEmpty, let segmentStart else { throw GPXError.noPoints }
            lists = [PointList(kind: .track, tag: segmentStart.tag, title: segmentStart.title, points: [])]
            spans = [segmentStart.at..<segmentStart.at]
        }

        var pieces: [Piece] = []
        var at = 0
        for (index, span) in spans.enumerated() {
            if span.lowerBound > at { pieces.append(.raw(at..<span.lowerBound)) }
            pieces.append(.list(index))
            at = span.upperBound
        }
        if at < bytes.count { pieces.append(.raw(at..<bytes.count)) }

        self.source = bytes
        self.pieces = pieces
        self.lists = lists
        self.names = names
        self.links = [:]
        self.nextID = nextID
        linkRepeatedWaypoints()
    }

    /// Pairs each waypoint with the track or route point at exactly the same place and time.
    private mutating func linkRepeatedWaypoints() {
        struct Key: Hashable { let lat, lon, time: UInt64 }
        func key(_ p: GPXPoint) -> Key {
            Key(lat: p.lat.bitPattern, lon: p.lon.bitPattern, time: p.time.isNaN ? 0 : p.time.bitPattern)
        }
        var waypoints: [Key: (Int, Int)] = [:]
        for l in lists.indices where !lists[l].isLine {
            for i in lists[l].points.indices where waypoints[key(lists[l].points[i])] == nil {
                waypoints[key(lists[l].points[i])] = (l, i)
            }
        }
        guard !waypoints.isEmpty else { return }
        for l in lists.indices where lists[l].isLine {
            for p in lists[l].points {
                guard let (wl, wi) = waypoints.removeValue(forKey: key(p)) else { continue }
                lists[wl].points[wi].flags.insert(.linkedCopy)
                let w = lists[wl].points[wi].id
                links[p.id] = w
                links[w] = p.id
            }
        }
    }
}
