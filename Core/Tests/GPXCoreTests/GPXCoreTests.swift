import XCTest
#if canImport(MapKit)
import MapKit
#endif
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import GPXCore

/// Same shape as a Polarsteps export: one line, every stop once as a named waypoint and once in the track.
let polarsteps = """
<gpx version="1.1" creator="Polarsteps Export JS"><name>Export</name>\
<wpt lat="48.85661400000001" lon="2.3522219"><time>2025-01-01T08:00:00.687488+00:00</time><name>Paris</name></wpt>\
<wpt lat="50.8503396" lon="4.3517103"><time>2025-01-03T08:00:00+00:00</time><name>Brussels &amp; around</name></wpt>\
<wpt lat="52.3675734" lon="4.9041389"><time>2025-01-05T08:00:00+00:00</time><name>Amsterdam</name></wpt>\
<trk><trkseg>\
<trkpt lat="48.85661400000001" lon="2.3522219"><time>2025-01-01T08:00:00.687488+00:00</time></trkpt>\
<trkpt lat="50.8503396" lon="4.3517103"><time>2025-01-03T08:00:00+00:00</time></trkpt>\
<trkpt lat="52.3675734" lon="4.9041389"><time>2025-01-05T08:00:00+00:00</time></trkpt>\
</trkseg></trk></gpx>
"""

/// Awkward but valid: declaration, comments, a prefix-free extension, self-closing points, single quotes, CDATA, two segments.
let garmin = """
<?xml version="1.0" encoding="UTF-8"?>
<!-- a <trkpt lat="1" lon="1"> in a comment -->
<gpx version="1.1" creator="x > y" xmlns:gpxtpx="http://example.com/tpx">
  <metadata><name>Ride</name><time>2024-05-01T00:00:00Z</time></metadata>
  <wpt lon='7.5' lat='46.5'><ele>1000</ele><name><![CDATA[Hut & café]]></name><sym>Lodge</sym></wpt>
  <rte><name>Plan</name><rtept lat="46.0" lon="7.0"/><rtept lat="46.1" lon="7.1"/></rte>
  <trk>
    <name>Morning</name>
    <trkseg>
      <trkpt lat="46.0000" lon="7.0000">
        <ele>500.0</ele>
        <time>2024-05-01T06:00:00Z</time>
        <extensions><gpxtpx:TrackPointExtension><gpxtpx:hr>120</gpxtpx:hr><gpxtpx:time>9</gpxtpx:time></gpxtpx:TrackPointExtension></extensions>
      </trkpt>
      <!-- pause -->
      <trkpt lat="46.0010" lon="7.0010">
        <ele>510.0</ele>
        <time>2024-05-01T06:10:00Z</time>
      </trkpt>
    </trkseg>
    <trkseg/>
    <trkseg>
      <trkpt lat="46.0020" lon="7.0020"><time>2024-05-01T07:00:00Z</time></trkpt>
    </trkseg>
  </trk>
</gpx>

"""

private func open(_ s: String) throws -> GPXEditor { GPXEditor(try GPXDocument(bytes: Array(s.utf8))) }
private func text(_ e: GPXEditor) throws -> String { String(decoding: try e.document.serialized(), as: UTF8.self) }

private func assertValidXML(_ s: String, file: StaticString = #filePath, line: UInt = #line) {
    let p = XMLParser(data: Data(s.utf8))
    XCTAssertTrue(p.parse(), "\(String(describing: p.parserError))", file: file, line: line)
}

final class ParsingTests: XCTestCase {
    func testUneditedFilesComeBackByteForByte() throws {
        for s in [polarsteps, garmin] { XCTAssertEqual(try text(open(s)), s) }
    }

    func testReadsLists() throws {
        let d = try open(garmin).document
        XCTAssertEqual(d.lists.map(\.title), ["Waypoints", "Plan", "Morning", "Morning, part 2"])
        XCTAssertEqual(d.lists.map(\.points.count), [1, 2, 2, 1])
        XCTAssertEqual(d.names[0], "Hut & café")
        XCTAssertEqual(d.lists[0].points[0].lat, 46.5)
        XCTAssertEqual(d.lists[2].points[0].elevation, 500)
        XCTAssertEqual(d.lists[2].points[0].time, GPXTime.parse("2024-05-01T06:00:00Z"))
        XCTAssertTrue(d.links.isEmpty)
    }

    func testLinksRepeatedStops() throws {
        let d = try open(polarsteps).document
        XCTAssertEqual(d.links.count, 6)
        XCTAssertEqual(d.pointCount, 3)
        XCTAssertEqual(d.name(of: d.lists[1].points[1]), "Brussels & around")
    }

    func testRejectsBrokenFiles() {
        func fails(_ s: String, _ e: GPXError, line: UInt = #line) {
            XCTAssertThrowsError(try open(s), line: line) { XCTAssertEqual($0 as? GPXError, e, line: line) }
        }
        fails("", .empty)
        fails("hello", .notGPX)
        fails("<kml></kml>", .notGPX)
        fails("<gpx></gpx>", .noPoints)
        fails(String(polarsteps.dropLast(40)), .truncated)
        fails("<gpx><wpt lat=\"91\" lon=\"0\"></wpt></gpx>", .badCoordinate(1))
        fails("<gpx><wpt lat=\"nan\" lon=\"0\"></wpt></gpx>", .badCoordinate(1))
        fails("<gpx><wpt lon=\"0\"></wpt></gpx>", .badCoordinate(1))
        fails("<?xml version=\"1.0\" encoding=\"UTF-16\"?><gpx></gpx>", .encoding)
    }

    func testTimes() {
        for s in ["2025-07-24T23:25:26Z", "1969-12-31T23:59:59Z", "2024-02-29T00:00:00.250Z", "2000-03-01T12:00:00Z"] {
            XCTAssertEqual(GPXTime.format(GPXTime.parse(s)!), s)
        }
        XCTAssertEqual(GPXTime.parse("2025-01-01T08:00:00+08:00"), GPXTime.parse("2025-01-01T00:00:00Z"))
        XCTAssertEqual(GPXTime.parse("2025-01-01T00:00:00-0330"), GPXTime.parse("2025-01-01T03:30:00Z"))
        XCTAssertEqual(GPXTime.parse("2025-07-24T23:25:26Z"), ISO8601DateFormatter().date(from: "2025-07-24T23:25:26Z")!.timeIntervalSince1970)
        XCTAssertNil(GPXTime.parse("yesterday"))
        XCTAssertNil(GPXTime.parse("2025-13-01T00:00:00Z"))
    }

    func testNumbersNeverUseExponents() {
        XCTAssertEqual(GPXDocument.coordinate(0.00001), "0.00001")
        XCTAssertEqual(GPXDocument.coordinate(-0.00000000001), "0")
        XCTAssertEqual(GPXDocument.coordinate(120), "120")
    }
}

final class EditingTests: XCTestCase {
    func testMoveChangesOnlyTheCoordinates() throws {
        var e = try open(garmin)
        e.move(PointRef(list: 2, index: 0), lat: 45.5, lon: 6.25)
        XCTAssertEqual(try text(e), garmin.replacingOccurrences(of: "lat=\"46.0000\" lon=\"7.0000\"", with: "lat=\"45.5\" lon=\"6.25\""))
    }

    func testMoveWithLonFirstAndSingleQuotes() throws {
        var e = try open(garmin)
        e.move(PointRef(list: 0, index: 0), lat: 1, lon: 2)
        XCTAssertEqual(try text(e), garmin.replacingOccurrences(of: "lon='7.5' lat='46.5'", with: "lon='2' lat='1'"))
    }

    func testMovingAStopMovesItsWaypoint() throws {
        var e = try open(polarsteps)
        XCTAssertEqual(e.move(PointRef(list: 1, index: 1), lat: 51, lon: 4), [0, 1])
        let s = try text(e)
        XCTAssertEqual(s, polarsteps.replacingOccurrences(of: "lat=\"50.8503396\" lon=\"4.3517103\"", with: "lat=\"51\" lon=\"4\""))
        XCTAssertEqual(try GPXDocument(bytes: Array(s.utf8)).links.count, 6)
    }

    func testRenamingAStopRenamesItsWaypointOnly() throws {
        var e = try open(polarsteps)
        let p = e[PointRef(list: 1, index: 1)]!
        e.update(PointRef(list: 1, index: 1), PointValues(lat: p.lat, lon: p.lon, elevation: p.elevation, time: p.time, name: "A < B & C"))
        XCTAssertEqual(try text(e), polarsteps.replacingOccurrences(of: "Brussels &amp; around", with: "A &lt; B &amp; C"))
        e.undo()
        XCTAssertEqual(try text(e), polarsteps)
    }

    func testDeletingAStopDeletesItsWaypoint() throws {
        var e = try open(polarsteps)
        e.delete([1: [1]])
        let s = try text(e)
        XCTAssertFalse(s.contains("50.8503396"))
        XCTAssertFalse(s.contains("Brussels"))
        XCTAssertEqual(e.document.pointCount, 2)
        assertValidXML(s)
    }

    func testInsertEstimatesTimeAndAddsWaypoint() throws {
        var e = try open(polarsteps)
        let ref = e.insert(list: 1, at: 1, lat: 49.85, lon: 3.35)!
        let p = e[ref]!
        XCTAssertTrue(p.flags.contains(.timeEstimated))
        let points = e.document.lists[1].points
        XCTAssertTrue(points[0].time < p.time && p.time < points[2].time)
        XCTAssertEqual(e.document.lists.map(\.points.count), [4, 4])
        XCTAssertEqual(e.document.lists[0].points[1].lat, 49.85)
        e.update(ref, PointValues(lat: p.lat, lon: p.lon, elevation: .nan, time: p.time, name: "Halfway"))
        let s = try text(e)
        assertValidXML(s)
        let again = try GPXDocument(bytes: Array(s.utf8))
        XCTAssertEqual(again.links.count, 8)
        XCTAssertEqual(again.name(of: again.lists[1].points[1]), "Halfway")
    }

    func testInsertAtTheEndsLeavesTimeEmpty() throws {
        var e = try open(polarsteps)
        let last = e.insert(list: 1, at: 3, lat: 53, lon: 5)!
        XCTAssertTrue(e[last]!.time.isNaN)
        let first = e.insert(list: 1, at: 0, lat: 40, lon: 1)!
        XCTAssertTrue(e[first]!.time.isNaN)
        XCTAssertEqual(e.document.lists[0].points.first?.lat, 40)
        XCTAssertEqual(e.document.lists[0].points.last?.lat, 53)
        assertValidXML(try text(e))
    }

    func testInsertInterpolatesElevationAndKeepsIndentation() throws {
        var e = try open(garmin)
        let ref = e.insert(list: 2, at: 1, lat: 46.0005, lon: 7.0005)!
        XCTAssertEqual(e[ref]!.elevation, 505, accuracy: 0.01)
        let s = try text(e)
        XCTAssertTrue(s.contains("</trkpt>\n      <trkpt lat=\"46.0005\" lon=\"7.0005\"><ele>505"))
        assertValidXML(s)
    }

    func testEditingAddsMissingChildrenInSchemaOrder() throws {
        var e = try open(garmin)
        let t = GPXTime.parse("2024-05-01T05:00:00Z")!
        e.update(PointRef(list: 1, index: 0), PointValues(lat: 46, lon: 7, elevation: 12.5, time: t, name: "Start"))
        e.update(PointRef(list: 3, index: 0), PointValues(lat: 46.002, lon: 7.002, elevation: 9, time: t, name: "End"))
        let s = try text(e)
        XCTAssertTrue(s.contains("<rtept lat=\"46.0\" lon=\"7.0\"><ele>12.5</ele><time>2024-05-01T05:00:00Z</time><name>Start</name></rtept>"))
        XCTAssertTrue(s.contains("<trkpt lat=\"46.0020\" lon=\"7.0020\"><ele>9</ele><time>2024-05-01T05:00:00Z</time><name>End</name></trkpt>"))
        assertValidXML(s)
    }

    func testClearingValuesRemovesThem() throws {
        var e = try open(garmin)
        e.update(PointRef(list: 2, index: 1), PointValues(lat: 46.001, lon: 7.001, elevation: .nan, time: .nan, name: nil))
        let s = try text(e)
        XCTAssertFalse(s.contains("510.0"))
        XCTAssertFalse(s.contains("06:10:00"))
        assertValidXML(s)
    }

    func testUndoAndRedoThroughManyRandomEdits() throws {
        var rng = SystemRandomNumberGenerator()
        for source in [polarsteps, garmin, makeTrack(500)] {
            var e = try open(source)
            var states = [try text(e)]
            for _ in 0..<60 {
                let lists = e.document.lists.indices.filter { !e.document.lists[$0].points.isEmpty }
                guard let l = lists.randomElement(using: &rng) else { break }
                let n = e.document.lists[l].points.count
                let i = Int.random(in: 0..<n)
                let lat = Double.random(in: -80...80), lon = Double.random(in: -179...179)
                switch Int.random(in: 0..<4) {
                case 0: e.move(PointRef(list: l, index: i), lat: lat, lon: lon)
                case 1: e.insert(list: l, at: i, lat: lat, lon: lon)
                case 2: e.delete([l: (0..<n).filter { _ in Int.random(in: 0..<20) == 0 } + []])
                default:
                    e.update(PointRef(list: l, index: i), PointValues(lat: lat, lon: lon, elevation: 5, time: 1000, name: "n\(i)"))
                }
                if e.undoStack.count == states.count { states.append(try text(e)) }
            }
            assertValidXML(states.last!)
            for s in states.dropLast().reversed() { e.undo(); XCTAssertEqual(try text(e), s) }
            XCTAssertEqual(states[0], source)
            XCTAssertNil(e.undoLabel)
            for s in states.dropFirst() { e.redo(); XCTAssertEqual(try text(e), s) }
        }
    }

    func testNoChangeMakesNoUndoStep() throws {
        var e = try open(garmin)
        let p = e[PointRef(list: 2, index: 0)]!
        e.update(PointRef(list: 2, index: 0), PointValues(lat: p.lat, lon: p.lon, elevation: p.elevation, time: p.time, name: nil))
        XCTAssertNil(e.undoLabel)
    }
}

final class GeometryTests: XCTestCase {
    #if canImport(MapKit)
    func testProjectionMatchesMapKit() {
        for (lat, lon) in [(0.0, 0.0), (48.85, 2.35), (-37.8, 144.9), (80, -179), (-8.7, 115.1)] {
            let ours = Geo.project(lat, lon), theirs = MKMapPoint(CLLocationCoordinate2D(latitude: lat, longitude: lon))
            XCTAssertEqual(ours.x, theirs.x, accuracy: 0.01)
            XCTAssertEqual(ours.y, theirs.y, accuracy: 0.01)
            let back = Geo.unproject(ours.x, ours.y)
            XCTAssertEqual(back.lat, lat, accuracy: 1e-9)
            XCTAssertEqual(back.lon, lon, accuracy: 1e-9)
        }
    }
    #endif

    func testNearestMatchesACheckOfEveryPoint() throws {
        let g = ListGeometry(try open(makeTrack(5000)).document.lists[0])
        for _ in 0..<200 {
            let k = Int.random(in: 0..<g.count)
            let x = g.xs[k] + .random(in: -50...50), y = g.ys[k] + .random(in: -50...50)
            let all = (0..<g.count).map { hypot(g.xs[$0] - x, g.ys[$0] - y) }.min()!
            XCTAssertEqual(g.nearestPoint(x, y, within: 100)!.distance, all, accuracy: 1e-6)
            XCTAssertLessThanOrEqual(g.nearestPlaceOnLine(x, y, within: 100)!.distance, all + 1e-6)
        }
    }

    func testClip() {
        let b = Box(minX: 0, minY: 0, maxX: 10, maxY: 10)
        XCTAssertTrue(b.clip(-5, 5, 15, 5)! == (0, 5, 10, 5))
        XCTAssertNil(b.clip(-5, 5, -1, 5))
        XCTAssertNil(b.clip(-5, 8, 3, 20))
    }

    func testDateLineCrossingIsDrawnOffBothEdges() throws {
        let s = "<gpx><trk><trkseg><trkpt lat=\"0\" lon=\"179\"/><trkpt lat=\"0\" lon=\"-179\"/></trkseg></trk></gpx>"
        let g = ListGeometry(try open(s).document.lists[0])
        var longest = 0.0, x = 0.0, lines = 0
        g.walkLine(in: Box(minX: 0, minY: 0, maxX: Geo.world, maxY: Geo.world), spacing: 0,
                   move: { a, _ in x = a }, line: { a, _ in longest = max(longest, abs(a - x)); x = a; lines += 1 })
        XCTAssertEqual(lines, 2)
        XCTAssertLessThan(longest, Geo.world / 100)
    }
}

final class SpeedTests: XCTestCase {
    /// Times are printed for the record; the limits are loose because the runner's speed varies.
    func testHundredThousandPoints() throws {
        let bytes = Array(makeTrack(100_000).utf8)
        func time<T>(_ what: String, limit: Double, _ f: () throws -> T) rethrows -> T {
            let t = Date(), r = try f(), ms = Date().timeIntervalSince(t) * 1000
            print("SPEED \(what): \((ms * 10).rounded() / 10) ms")
            XCTAssertLessThan(ms, limit, what)
            return r
        }
        print("SPEED file size: \(bytes.count / 1_000_000) MB")
        let d = try time("open", limit: 2000) { try GPXDocument(bytes: bytes) }
        var e = GPXEditor(d)
        let g = time("prepare for drawing", limit: 500) { ListGeometry(e.document.lists[0]) }
        _ = time("tap", limit: 50) { g.nearestPoint(g.xs[50_000], g.ys[50_000], within: 100) }
        var n = 0
        time("draw everything", limit: 100) {
            g.walkLine(in: g.bounds, spacing: (g.bounds.maxX - g.bounds.minX) / 400, move: { _, _ in }, line: { _, _ in n += 1 })
        }
        time("move a point", limit: 100) { e.move(PointRef(list: 0, index: 50_000), lat: 1, lon: 1) }
        time("delete half", limit: 300) { e.delete([0: Array(stride(from: 0, to: 100_000, by: 2))]) }
        time("undo", limit: 300) { e.undo() }
        _ = try time("save", limit: 1000) { try e.document.serialized() }
    }
}

func makeTrack(_ n: Int) -> String {
    var s = "<gpx version=\"1.1\"><trk><trkseg>\n"
    for i in 0..<n {
        let a = Double(i) / 300
        s += "<trkpt lat=\"\(46 + 0.3 * sin(a) + Double(i) * 1e-6)\" lon=\"\(7 + 0.3 * cos(a * 1.1))\"><ele>\(500 + i % 90)</ele><time>\(GPXTime.format(1.7e9 + Double(i)))</time></trkpt>\n"
    }
    return s + "</trkseg></trk></gpx>"
}
