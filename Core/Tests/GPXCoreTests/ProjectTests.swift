import XCTest
@testable import GPXCore

final class ProjectTests: XCTestCase {
    private func open(_ s: String) throws -> GPXDocument { try GPXDocument(data: Data(s.utf8)) }

    /// Started without a file: kept while it's empty, and a proper GPX file once there are points.
    func testBlankProject() throws {
        let blank = try GPXDocument.blank()
        XCTAssertEqual(blank.pointCount, 0)
        XCTAssertNil(Route(blank))
        let empty = Data(try blank.serialized())
        XCTAssertThrowsError(try GPXDocument(data: empty))
        XCTAssertEqual(try GPXDocument(data: empty, allowingEmpty: true).lists.count, 1)

        var e = GPXEditor(try GPXDocument(data: empty, allowingEmpty: true))
        for (i, c) in [(51.5, -0.12), (48.86, 2.35), (41.9, 12.5)].enumerated() { XCTAssertNotNil(e.insert(list: 0, at: i, lat: c.0, lon: c.1)) }
        let ref = PointRef(list: 0, index: 1), p = try XCTUnwrap(e[ref])
        e.update(ref, PointValues(lat: p.lat, lon: p.lon, elevation: p.elevation, time: p.time, name: "Paris"))
        let bytes = try e.document.serialized(), text = String(decoding: bytes, as: UTF8.self)
        XCTAssertTrue(text.contains("<trkseg>\n      <trkpt lat=\"51.5\" lon=\"-0.12\"></trkpt>\n      <trkpt"), text)
        let again = try GPXDocument(bytes: bytes)
        XCTAssertEqual(again.lists.count, 1)
        XCTAssertEqual(again.lists[0].title, "New Trip")
        XCTAssertEqual(again.lists[0].points.map { again.name(of: $0) }, [nil, "Paris", nil])
        XCTAssertEqual(try XCTUnwrap(Route(again)).legs.count, 2)

        // Everything taken away again, also after it was read from a file.
        for _ in 0..<4 { e.undo() }
        XCTAssertEqual(Data(try e.document.serialized()), empty)
        var f = GPXEditor(again)
        f.delete([0: [0, 1, 2]])
        XCTAssertEqual(try GPXDocument(bytes: f.document.serialized(), allowingEmpty: true).pointCount, 0)
    }

    func testPathBetweenPoints() throws {
        var e = GPXEditor(try GPXDocument.blank())
        e.insert(list: 0, at: 0, lat: 0, lon: 0, name: "Start & go")
        e.insert(list: 0, at: 1, lat: 0, lon: 3)
        let ids = e.document.lists[0].points.map(\.id), before = try e.document.serialized()
        // Joined to the edit that led to it.
        let c = try XCTUnwrap(e.setPath(from: ids[0], to: ids[1], [(1, 1), (1, 2)], after: e.revision))
        XCTAssertEqual(e.document.lists[0].points.map(\.lon), [0, 1, 2, 3])
        XCTAssertEqual([0, 1].map(c.moved), [0, 3])
        XCTAssertEqual(e.undoStack.count, 2)
        // Another way instead, on its own as something else came between.
        let d = try XCTUnwrap(e.setPath(from: ids[0], to: ids[1], [(2, 1.5)], after: 0))
        XCTAssertEqual(e.document.lists[0].points.map(\.lon), [0, 1.5, 3])
        XCTAssertEqual([0, 1, 2, 3].map(d.moved), [0, nil, nil, 2])
        XCTAssertEqual(e.undoStack.count, 3)
        let near = e.document.neighbours(of: 0, in: 0, skipping: Set(d.ids))
        XCTAssertNil(near.before)
        XCTAssertEqual(near.after, 2)
        e.undo()
        XCTAssertEqual(e.document.lists[0].points.map(\.lon), [0, 1, 2, 3])
        e.undo()
        XCTAssertEqual(e.document.lists[0].points.map(\.id), [ids[0]])
        XCTAssertNil(e.setPath(from: ids[0], to: ids[1], [], after: 0))
        e.redo()
        XCTAssertEqual(e.document.lists[0].points.map(\.lon), [0, 1, 2, 3])
        XCTAssertNotNil(e.setPath(from: ids[0], to: ids[1], [], after: 0))
        XCTAssertEqual(try e.document.serialized(), before)
        XCTAssertEqual(try GPXDocument(bytes: before).names.values.first, "Start & go")
    }

    func testPathFillsInTimesAndLeavesOutStraightPoints() throws {
        var e = GPXEditor(try open(polarsteps))
        let l = try XCTUnwrap(e.document.lists.firstIndex { $0.isLine }), p = e.document.lists[l].points, count = e.document.pointCount
        e.setPath(from: p[0].id, to: p[1].id, [((p[0].lat + p[1].lat) / 2, (p[0].lon + p[1].lon) / 2)], after: 0)
        let mid = e.document.lists[l].points[1]
        XCTAssertEqual(mid.time, (p[0].time + p[1].time) / 2, accuracy: abs(p[1].time - p[0].time) * 0.02)
        XCTAssertTrue(mid.flags.contains(.timeEstimated))
        // Not a stop, so no waypoint either.
        XCTAssertEqual(e.document.pointCount, count + 1)
        // A new stop's name goes on its waypoint.
        let at = e.document.lists[l].points.count, ref = try XCTUnwrap(e.insert(list: l, at: at, lat: 50, lon: 5, name: "Liège"))
        XCTAssertEqual(e.document.name(of: try XCTUnwrap(e[ref])), "Liège")

        let line = (0...1000).map { (lat: 50.0, lon: 5 + Double($0) / 10_000) } + [(lat: 50.1, lon: 5.1)]
        XCTAssertEqual(Path.simplified(line).map(\.lon), [5, 5.1, 5.1])
        let bend = (0...1000).map { (lat: 50 + 0.1 * sin(Double($0) / 100), lon: 5 + Double($0) / 10_000) }
        XCTAssertTrue((20...200).contains(Path.simplified(bend).count))
    }

    func testProjectComesBackWhole() throws {
        let d = try open(polarsteps), stop = d.lists[1].points[1].id
        var s = VideoSettings(), c = RouteChoices()
        VideoPreset.overland.apply(to: &s)
        let look = s
        s.title = "Überland"
        s.zoom = 2
        c.names[stop] = "Bruxelles"
        c.marks[stop] = .dot
        c.legs[stop] = .init(model: .lorry, seconds: 3, zoom: 2)
        c.addedCountries = ["Luxembourg"]
        let p = Project(file: "Trip.gpx", gpx: Data(polarsteps.utf8), estimated: [[1, 0]], settings: s, look: look, choices: c.saved(d, file: "Trip.gpx"), image: Data([1, 2, 3]))
        let data = try p.data()
        XCTAssertTrue(Project.isProject(data))
        XCTAssertFalse(Project.isProject(Data(polarsteps.utf8)))
        let q = try Project(data)
        XCTAssertEqual(q.gpx, Data(polarsteps.utf8))
        XCTAssertEqual(q.settings, s)
        XCTAssertEqual(q.look, look)
        XCTAssertEqual(q.estimated, [[1, 0]])
        XCTAssertEqual(q.image, Data([1, 2, 3]))
        XCTAssertEqual(RouteChoices(q.choices, try GPXDocument(data: q.gpx)), c)
        XCTAssertThrowsError(try Project(Data("{\"a\":1}".utf8)))
        XCTAssertThrowsError(try Project(Data(polarsteps.utf8)))
    }

    /// Choices kept by an earlier version know nothing of names.
    func testOldChoicesStillOpen() throws {
        let old = #"{"file":"a.gpx","hidden":[],"legs":[],"marks":{},"from":0,"to":1}"#
        XCTAssertNoThrow(try JSONDecoder().decode(RouteChoices.Saved.self, from: Data(old.utf8)))
    }

    func testNamesComeFromWaypoints() throws {
        // The second place is there twice, a little off and with names of its own; the waypoints know better.
        let d = try open("""
        <gpx><wpt lat="1.00001" lon="1"><time>2025-01-01T08:00:00Z</time><name>First night</name></wpt>\
        <wpt lat="2" lon="2.00001"><time>2025-01-03T08:00:00Z</time><name>Going</name></wpt>\
        <wpt lat="2" lon="2.00001"><time>2025-01-09T08:00:00Z</time><name>Coming back</name></wpt>\
        <trk><trkseg><trkpt lat="1" lon="1"><time>2025-01-01T08:00:00Z</time><name>Point 1</name></trkpt>\
        <trkpt lat="2" lon="2"><time>2025-01-03T08:00:00Z</time></trkpt><trkpt lat="3" lon="3"><time>2025-01-05T08:00:00Z</time></trkpt>\
        <trkpt lat="2" lon="2"><time>2025-01-09T08:00:00Z</time></trkpt></trkseg></trk></gpx>
        """)
        XCTAssertEqual(Route(d)?.points.map(\.name), ["First night", "Going", nil, "Coming back"])
        var c = RouteChoices()
        c.names[d.lists[1].points[2].id] = "By hand"
        c.names[d.lists[1].points[0].id] = "Start"
        XCTAssertEqual(Route(d, c)?.points.map(\.name), ["Start", "Going", "By hand", "Coming back"])
        // Without times, both visits still get a name.
        let plain = try open("""
        <gpx><wpt lat="2" lon="2"><name>Going</name></wpt><wpt lat="2" lon="2.00001"><name>Coming back</name></wpt>\
        <trk><trkseg><trkpt lat="2" lon="2"><time>2025-01-03T08:00:00Z</time></trkpt><trkpt lat="3" lon="3"/><trkpt lat="2" lon="2"/></trkseg></trk></gpx>
        """)
        XCTAssertEqual(Set(Route(plain)!.points.compactMap(\.name)), ["Going", "Coming back"])
    }

    func testLinkedWaypointNameWins() throws {
        let d = try open("""
        <gpx><wpt lat="1" lon="1"><name>My step</name></wpt><trk><trkseg><trkpt lat="1" lon="1"><name>Point 1</name></trkpt><trkpt lat="2" lon="2"/></trkseg></trk></gpx>
        """)
        XCTAssertEqual(d.name(of: d.lists[1].points[0]), "My step")
        var e = GPXEditor(d)
        e.update(PointRef(list: 1, index: 0), PointValues(lat: 1, lon: 1, elevation: .nan, time: .nan, name: "New"))
        XCTAssertEqual(e.document.name(of: e.document.lists[1].points[0]), "New")
        let again = try GPXDocument(bytes: e.document.serialized())
        XCTAssertEqual(again.name(of: again.lists[1].points[0]), "New")
    }

    func testLooksOnlyWarnAboutChangesMadeByHand() {
        var s = VideoSettings()
        VideoPreset.trip.apply(to: &s)
        let look = s
        XCTAssertEqual(VideoPreset.night.replaces(s, since: look), [])
        // The title, the format and the units aren't part of a look.
        s.title = "A"; s.aspect = .square; s.miles = true
        XCTAssertEqual(VideoPreset.night.replaces(s, since: look), [])
        s.lineWidth = 2; s.zoom = 3
        XCTAssertEqual(VideoPreset.night.replaces(s, since: look), ["Zoom", "Line Thickness"])
        // Changed by hand to just what the look sets.
        s = look
        s.sky = .night
        XCTAssertEqual(VideoPreset.night.replaces(s, since: look), [])
        XCTAssertEqual(VideoPreset.atlas.replaces(s, since: look), ["Sky"])
        // Without a record, an untouched look is recognised.
        XCTAssertEqual(VideoPreset.night.replaces(look, since: nil), [])
    }

    /// Every field a look changes has a name for the warning.
    func testEveryFieldOfALookHasAName() throws {
        func fields(_ s: VideoSettings) throws -> [String: NSObject] {
            (try JSONSerialization.jsonObject(with: JSONEncoder().encode(s)) as! [String: Any]).mapValues { $0 as! NSObject }
        }
        let known = Set(VideoPreset.names.map(\.key)), all = try fields(VideoSettings())
        XCTAssertEqual(known.subtracting(all.keys), [])
        for a in VideoPreset.allCases { for b in VideoPreset.allCases {
            var s = VideoSettings()
            a.apply(to: &s)
            let before = try fields(s)
            b.apply(to: &s)
            for (key, value) in try fields(s) where before[key] != value { XCTAssertTrue(known.contains(key), key) }
        } }
    }

    func testHistoryJoinsQuickChanges() {
        var h = History<Int>(), v = 0
        func set(_ new: Int, _ t: Double) { h.changed(from: v, at: t); v = new }
        set(1, 0); set(2, 0.1); set(3, 0.2)
        set(4, 5)
        v = h.undo(v)!
        XCTAssertEqual(v, 3)
        v = h.undo(v)!
        XCTAssertEqual(v, 0)
        XCTAssertNil(h.undo(v))
        v = h.redo(v)!
        XCTAssertEqual(v, 3)
        set(9, 5.1)
        XCTAssertFalse(h.canRedo)
        XCTAssertEqual(h.undo(v), 3)
    }

    private func resource(_ name: String) throws -> Data {
        try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../App/Resources/" + name))
    }

    func testLocalNames() throws {
        let table = try resource("names.tsv"), map = try XCTUnwrap(CountryMap(resource("countries.bin"))), places = PlaceNames(try resource("places.tsv"))
        XCTAssertNil(LocalNames(table, preferred: "en-AU"))
        let es = try XCTUnwrap(LocalNames(table, preferred: "es-MX"))
        XCTAssertEqual(es.country("Germany", code: "DE"), "Alemania")
        XCTAssertEqual(es.city("London"), "Londres")
        XCTAssertEqual(es.city("Nowhere"), "Nowhere")
        XCTAssertEqual(LocalNames(table, preferred: "zh-Hant-TW")?.language, "zht")
        XCTAssertEqual(LocalNames(table, preferred: "zh-Hans-CN")?.language, "zh")
        let there = es.places(places, map)
        XCTAssertEqual(there.places.count, places.places.count)
        XCTAssertTrue(there.places.contains { $0.isCountry && $0.name == "Francia" })
        // Norwegian has no column, but the system knows its countries.
        XCTAssertEqual(LocalNames(table, preferred: "nb-NO")?.country("Germany", code: "DE"), "Tyskland")
    }

    /// A trip without elevations gets its profile from the heights of the land.
    func testProfileFromTheLand() throws {
        let r = try XCTUnwrap(Route(open(polarsteps))), places = Storyboard.heightPlaces(r)
        XCTAssertEqual(places.count, 160)
        XCTAssertLessThanOrEqual(Storyboard.heightTiles(places).tiles.count, 40)
        var s = VideoSettings()
        s.showProfile = true
        XCTAssertTrue(Storyboard(r, .init(), s).profile.isEmpty)
        XCTAssertEqual(Storyboard(r, .init(), s, heights: places.indices.map(Double.init)).profile.count, 160)
    }
}

final class LogoTests: XCTestCase {
    /// A map's lower edge as Apple draws it: an apple and a word at the left, small print further along.
    func testLogoIsToldFromTheSmallPrint() throws {
        let w = 960, h = 600
        var p = [UInt8](repeating: 40, count: w * h * 4)
        func box(_ x: Int, _ y: Int, _ bw: Int, _ bh: Int, _ v: UInt8) {
            for j in y..<y + bh { for i in x..<x + bw { for c in 0..<3 { p[(j * w + i) * 4 + c] = v } } }
        }
        box(30, 540, 36, 42, 230)
        for i in 0..<4 { box(75 + i * 28, 546, 22, 34, 230) }
        for i in 0..<5 { box(230 + i * 16, 560, 11, 18, 200) }
        let m = try XCTUnwrap(LogoCutter.find(p, width: w, height: h, row: w * 4, scale: 3))
        XCTAssertEqual(m.width, 75 + 3 * 28 + 22 - 30 + 2)
        XCTAssertEqual(m.height, 44)
        XCTAssertEqual(m.alpha[0], 0)
        XCTAssertEqual(m.alpha[m.width * 20 + 10], 255)
        // Nothing but sea.
        XCTAssertNil(LogoCutter.find([UInt8](repeating: 9, count: w * h * 4), width: w, height: h, row: w * 4, scale: 3))
    }
}

final class DrawingTests: XCTestCase {
    func testAxesFollowTheSurface() {
        for width in [Geo.world / 2, Geo.world / 60, Geo.world / 300, Geo.world / 5000] {
            let v = CameraView(CameraState(x: Geo.world * 0.52, y: Geo.world * 0.4, width: width, heading: 0.4, tilt: 0.7), width: 1080, height: 1920, round: true)
            for (dx, dy) in [(0.0, 0.0), (0.3, 0.1), (-0.2, -0.3), (0.01, -0.02)] {
                let x = v.state.x + dx * Geo.world, y = v.state.y + dy * Geo.world, e = Geo.world * 1e-6
                let a = v.axes(x, y), east = unit(v.local(x + e, y) - v.local(x - e, y)), north = unit(v.local(x, y - e) - v.local(x, y + e))
                XCTAssertGreaterThan(dot(a.east, east), 0.99999)
                XCTAssertGreaterThan(dot(a.north, north), 0.99999)
                XCTAssertGreaterThan(dot(a.up, unit(cross(east, north))), 0.99999)
            }
        }
    }

    private func area(_ item: OverlayItem) -> Double {
        var sum = 0.0
        for case .shapes(let v) in OverlayMesh.build([item], width: 200, height: 200) {
            for i in stride(from: 0, to: v.count, by: 3) {
                let p = (0..<3).map { k -> SIMD2<Double> in
                    let q = v[i + k].position
                    return SIMD2(Double(q.x + 1) * 100, Double(1 - q.y) * 100)
                }
                let a = p[1] - p[0], b = p[2] - p[0]
                let twice: Double = a.x * b.y - a.y * b.x
                sum += abs(twice) / 2
            }
        }
        return sum
    }

    func testShapesCoverWhatTheyShould() {
        let ink = OverlayItem.Ink(.white)
        XCTAssertEqual(area(.box(x: 10, y: 10, width: 100, height: 40, corner: 0, fill: ink)), 4000, accuracy: 1)
        XCTAssertEqual(area(.box(x: 10, y: 10, width: 100, height: 40, corner: 20, fill: ink)), 60 * 40 + .pi * 400, accuracy: 8)
        XCTAssertEqual(area(.circle(x: 100, y: 100, r: 30, fill: ink, stroke: nil, width: 0)), .pi * 900, accuracy: 10)
        XCTAssertEqual(area(.circle(x: 100, y: 100, r: 30, fill: nil, stroke: ink, width: 6)), Double.pi * 360, accuracy: 10)
        // A jagged profile, both ways round.
        let tops = (0...40).map { i -> SIMD2<Double> in SIMD2(10 + Double(i) * 4, 100 - Double(i * 37 % 50)) }
        var wanted = 0.0
        for i in 1...40 { wanted += 4 * (150 - (tops[i].y + tops[i - 1].y) / 2) }
        let all = [SIMD2(10.0, 150.0)] + tops + [SIMD2(170.0, 150.0)]
        XCTAssertEqual(area(.path(all, closed: true, fill: ink, stroke: nil, width: 0)), wanted, accuracy: 1)
        XCTAssertEqual(area(.path(all.reversed(), closed: true, fill: ink, stroke: nil, width: 0)), wanted, accuracy: 1)
        XCTAssertEqual(area(.shade(from: 50, to: 150, ink: ink)), 200 * 150, accuracy: 1)
        XCTAssertEqual(area(.path([SIMD2(20, 20), SIMD2(20, 80)], closed: false, fill: nil, stroke: ink, width: 4)), 64 * 4, accuracy: 1)
    }

    func testTextSizesComeInSteps() {
        for s in stride(from: 1.0, to: 400, by: 0.37) {
            let r = OverlayMesh.roundSize(s)
            XCTAssertGreaterThanOrEqual(r, s * 0.9999)
            XCTAssertLessThan(r, s * 1.081)
            XCTAssertEqual(OverlayMesh.roundSize(r), r, accuracy: r * 1e-6)
        }
    }
}
