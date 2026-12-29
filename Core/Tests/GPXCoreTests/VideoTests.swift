import XCTest
@testable import GPXCore

final class VideoTests: XCTestCase {
    private let trip = [("Lisbon", 38.72, -9.14), ("Madrid", 40.42, -3.70), ("Bangkok", 13.75, 100.50), ("Tokyo", 35.68, 139.69), ("San Francisco", 37.77, -122.42)]

    private func document(_ stops: [(String, Double, Double)]? = nil) throws -> GPXDocument {
        let points = (stops ?? trip).enumerated().map { i, s in
            "<trkpt lat=\"\(s.1)\" lon=\"\(s.2)\"><ele>\(10 * i)</ele><time>2024-0\(i + 1)-01T10:00:00Z</time><name>\(s.0)</name></trkpt>"
        }.joined()
        return try GPXDocument(data: Data("<gpx version=\"1.1\"><trk><name>Trip</name><trkseg>\(points)</trkseg></trk></gpx>".utf8))
    }

    private func maker(_ s: VideoSettings, _ c: RouteChoices = .init(), _ d: GPXDocument? = nil) throws -> FrameMaker {
        let route = try XCTUnwrap(Route(d ?? document(), c))
        let board = Storyboard(route, c, s, Journey(route, Self.countries)), size = s.size(shortSide: 540)
        return FrameMaker(board, land: TerrainMap(), borders: try borders(), places: try places(), countries: Self.countries, width: size.width, height: size.height,
                          measure: { t, size, _ in Double(t.count) * size * 0.6 })
    }

    private static let countries: CountryMap = {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../App/Resources/countries.bin")
        return (try? Data(contentsOf: file)).flatMap { CountryMap($0) } ?? .none
    }()

    /// However long the trip, the last picture has all of it: only a whole Earth turns at the end.
    func testWholeRouteIsInViewAtTheEnd() throws {
        for km in Array(stride(from: 10.0, to: 600, by: 5)) + Array(stride(from: 600, through: 4000, by: 100)) {
            // From Melbourne to the north-east, on flat and round maps alike.
            let far = km / 111.2 * 0.7
            let text = (0...80).map { "<trkpt lat=\"\(-37.8 + far * Double($0) / 80)\" lon=\"\(145 + far * 1.25 * Double($0) / 80)\"/>" }.joined()
            let route = try XCTUnwrap(Route(try GPXDocument(data: Data("<gpx><trk><trkseg>\(text)</trkseg></trk></gpx>".utf8))))
            var s = VideoSettings()
            VideoPreset.trip.apply(to: &s)
            s.suit(route)
            s.globe = true
            s.endTurn = true
            let board = Storyboard(route, .init(), s), (w, h) = s.size(shortSide: 720)
            for c in [board.cameras[0], board.cameras[board.cameras.count - 1]] {
                let v = CameraView(c, width: Double(w), height: Double(h), round: true)
                for p in route.points {
                    let q = try XCTUnwrap(v.screen(v.local(p.x, p.y)), "\(km) km")
                    XCTAssertTrue(q.x > 0 && q.x < Double(w) && q.y > 0 && q.y < Double(h), "\(km) km: \(Int(q.x)), \(Int(q.y))")
                }
            }
        }
    }

    func testCountries() throws {
        let map = Self.countries
        func name(_ lat: Double, _ lon: Double) -> String? { let p = Geo.project(lat, lon); return map.find(p.x, p.y).map { map.countries[$0].name } }
        for (lat, lon, n) in [(48.85, 2.35, "France"), (52.37, 4.90, "Netherlands"), (13.75, 100.5, "Thailand"), (-33.87, 151.1, "Australia"), (42.44, 19.26, "Montenegro"),
                              (43.74, 7.42, "Monaco"), (1.35, 103.82, "Singapore"), (64.7, 177.0, "Russia"), (17.97, 102.63, "Laos"), (-29.6, 28.2, "Lesotho")] {
            XCTAssertEqual(name(lat, lon), n)
        }
        XCTAssertNil(name(0, -30))
        XCTAssertEqual(map.countries.first { $0.code == "PT" }?.flag, "🇵🇹")
        XCTAssertNil(CountryMap(Data("CTR1".utf8) + Data([9, 9, 9, 9, 9, 9])))
    }

    /// A long way, twenty places close together, and a long way again.
    func testSameSpeedEverywhere() throws {
        let stops = [("A", 40.0, 0.0), ("B", 40.0, 40.0)] + (1...20).map { ("C\($0)", 40.0, 40 + Double($0) * 0.1) } + [("D", 40.0, 82.0)]
        let points = stops.enumerated().map { i, s in
            "<trkpt lat=\"\(s.1)\" lon=\"\(s.2)\"><time>2024-01-\(i < 9 ? "0" : "")\(i + 1)T10:00:00Z</time><name>\(s.0)</name></trkpt>"
        }.joined()
        let file = try GPXDocument(data: Data("<gpx version=\"1.1\"><trk><trkseg>\(points)</trkseg></trk></gpx>".utf8))
        let route = try XCTUnwrap(Route(file))
        XCTAssertGreaterThan(route.legs.count, 15)
        var s = VideoSettings()
        s.travel = 30
        s.stopHold = 0
        func times(_ t: VideoSettings.Timing) -> [Double] { s.timing = t; return Storyboard(route, .init(), s).legTimes }
        let steady = times(.steady), speeds = zip(route.legs, steady).map { $0.metres / $1 }
        XCTAssertEqual(steady.reduce(0, +), 30, accuracy: 0.01)
        XCTAssertLessThan(try XCTUnwrap(speeds.max()) / XCTUnwrap(speeds.min()), 1.001)
        // The others share the time out in their own way.
        let near = { (t: [Double]) in t.dropFirst().dropLast().reduce(0, +) }
        let balanced = near(times(.balanced)), equal = near(times(.equalLegs))
        XCTAssertGreaterThan(balanced, near(steady) * 3)
        XCTAssertGreaterThan(equal, balanced * 1.3)
    }

    func testBothTitleLinesAtBothEnds() throws {
        var s = VideoSettings()
        s.title = "London"
        s.subtitle = "Two years overland"
        func texts(_ s: VideoSettings, _ t: Double) throws -> [String] {
            let m = try maker(s)
            return m.scene(at: t < 0 ? m.board.duration + t : t).overlay.compactMap { if case .text(let t) = $0 { t.string } else { nil } }
        }
        for t in [1.5, -0.1] {
            let shown = try texts(s, t)
            XCTAssertTrue(shown.contains(s.title) && shown.contains(s.subtitle), "\(t)")
        }
        s.showTitle = false
        XCTAssertFalse(try texts(s, -0.1).contains(s.subtitle))
    }

    func testOverlandJourney() throws {
        let stops: [(String, Double, Double)] = [("London", 51.5, -0.12), ("Paris", 48.86, 2.35), ("Rome", 41.9, 12.5), ("Tunis", 36.8, 10.18), ("Algiers", 36.75, 3.06)]
        let route = try XCTUnwrap(Route(try document(stops)))
        let journey = Journey(route, Self.countries)
        XCTAssertEqual(journey.visits.map(\.name), ["United Kingdom", "France", "Italy", "Tunisia", "Algeria"])
        XCTAssertEqual(journey.atSea, [false, false, true, false])
        for (a, b) in zip(journey.visits, journey.visits.dropFirst()) { XCTAssertLessThan(a.entered, b.entered) }
        // The border into France is crossed on the way, not on arriving in Paris.
        XCTAssertLessThan(journey.visits[1].entered, route.points[1].distance * 0.8)
        var s = VideoSettings()
        VideoPreset.overland.apply(to: &s)
        let b = Storyboard(route, .init(), s, journey)
        XCTAssertFalse(b.models.contains(where: \.flies))
        XCTAssertEqual(b.models[2], .ship)
        XCTAssertEqual(b.total(.flights)?.value, "0")
        XCTAssertEqual(b.total(.countries)?.value, "5")
        XCTAssertEqual(b.total(.continents)?.value, "2")
        XCTAssertEqual(b.total(.days)?.value, "122")
        XCTAssertTrue(b.caption.contains("5 countries") && b.caption.contains("0 flights"))
        var c = RouteChoices()
        c.hiddenCountries = ["Italy"]
        XCTAssertEqual(Storyboard(route, c, s, journey).visits.map(\.number), [1, 2, 3, 4])
    }

    private var resources: URL { URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../../App/Resources") }
    private func borders() throws -> BorderLines { try XCTUnwrap(BorderLines(Data(contentsOf: resources.appendingPathComponent("borders.bin")))) }
    private func places() throws -> PlaceNames { PlaceNames(try Data(contentsOf: resources.appendingPathComponent("places.tsv"))) }

    private func check(_ f: FrameScene, _ what: String) {
        for v in f.sky + f.line + f.model { XCTAssertTrue((v.position * 0 + v.color * 0).sum() == 0, "\(what): not a number"); if (v.position * 0).sum() != 0 { return } }
        for t in f.tiles { XCTAssertEqual((t.matrix.0 + t.matrix.1 + t.matrix.2 + t.matrix.3).sum() * 0, 0, what) }
        XCTAssertFalse(f.tiles.isEmpty, what)
        XCTAssertLessThanOrEqual(f.tiles.count, 90, what)
    }

    func testEveryChoiceDraws() throws {
        var looks: [(String, VideoSettings)] = [("default", .init())]
        for p in VideoPreset.allCases { var s = VideoSettings(); p.apply(to: &s); looks.append((p.title, s)) }
        func each<T: CaseIterable>(_ path: WritableKeyPath<VideoSettings, T>) {
            for v in T.allCases { var s = VideoSettings(); s[keyPath: path] = v; looks.append(("\(v)", s)) }
        }
        each(\.aspect); each(\.mapStyle); each(\.timing); each(\.camera); each(\.marker); each(\.sky); each(\.borders); each(\.lineColoring)
        each(\.pins); each(\.pinStyle); each(\.names); each(\.namePlace); each(\.nameDetail); each(\.font); each(\.textLook); each(\.infoPlace)
        for m in ModelKind.allCases { var s = VideoSettings(); s.automaticModel = false; s.model = m; looks.append((m.title, s)) }
        var s = VideoSettings()
        s.globe = false; s.joinGaps = false; s.countryNames = true; s.cityNames = true; s.showSpeed = true; s.showElevation = true; s.showProfile = true
        s.showProgress = true; s.intro = 0; s.outro = 0; s.stopHold = 0; s.miles = true
        looks.append(("flat with everything", s))
        s.globe = true; s.northUp = true; s.imageLies = true; s.markerTurns = true; s.marker = .image; s.tilt = 78; s.zoom = 5
        looks.append(("ball with everything", s))
        for (name, s) in looks {
            let m = try maker(s)
            for f in [0, 0.05, 0.3, 0.5, 0.71, 0.95, 1] { check(m.scene(at: m.board.duration * f), name) }
        }
    }

    func testOnlyVisitedCountriesCount() throws {
        func route(_ stops: [(Double, Double, String?)], hours: Double) throws -> Route {
            let points = stops.enumerated().map { i, s in
                let time = ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: 1_700_000_000 + Double(i) * hours * 3600))
                return "<trkpt lat=\"\(s.0)\" lon=\"\(s.1)\"><time>\(time)</time>\(s.2.map { "<name>\($0)</name>" } ?? "")</trkpt>"
            }.joined()
            return try XCTUnwrap(Route(GPXDocument(data: Data("<gpx version=\"1.1\"><trk><trkseg>\(points)</trkseg></trk></gpx>".utf8))))
        }
        func names(_ r: Route, _ rules: Journey.Rules? = nil) -> [String] { Journey(r, Self.countries, rules).visits.map(\.name) }
        // Paris to Berlin: the line crosses Belgium, where there's no point.
        let direct = try route([(48.86, 2.35, "Paris"), (52.52, 13.4, "Berlin")], hours: 12)
        XCTAssertEqual(names(direct), ["France", "Germany"])
        // The same with a recorded point in Belgium: by road it counts, at the speed of a plane it doesn't.
        let stops: [(Double, Double, String?)] = [(48.86, 2.35, "Paris"), (50.5, 5.0, nil), (52.52, 13.4, "Berlin")]
        XCTAssertEqual(names(try route(stops, hours: 6)), ["France", "Belgium", "Germany"])
        XCTAssertEqual(names(try route(stops, hours: 0.6)), ["France", "Germany"])
        // A point 1 km over the border isn't a visit, unless it's a place with a name.
        XCTAssertEqual(names(try route([(48.5, 7.6, "Strasbourg"), (48.57, 7.815, nil), (48.86, 2.35, "Paris")], hours: 6)), ["France"])
        XCTAssertEqual(names(try route([(48.5, 7.6, "Strasbourg"), (48.57, 7.815, "Kehl"), (48.86, 2.35, "Paris")], hours: 6)), ["France", "Germany"])
        // By hand: in order when the line crosses it, at the closest place when it doesn't.
        var c = RouteChoices()
        c.addedCountries = ["Belgium", "Portugal"]
        let added = Journey(direct, Self.countries, .init(direct, c))
        XCTAssertEqual(added.visits.map(\.name).sorted(), ["Belgium", "France", "Germany", "Portugal"])
        let belgium = try XCTUnwrap(added.visits.first { $0.name == "Belgium" })
        XCTAssertTrue(belgium.isAdded && belgium.entered > 0 && belgium.entered < direct.metres)
        XCTAssertEqual(added.visits.first { $0.name == "Portugal" }?.entered, 0)
        XCTAssertEqual(Storyboard(direct, c, .init(), added).total(.countries)?.value, "4")
        let d = try document()
        XCTAssertEqual(RouteChoices(c.saved(d, file: "a"), d).addedCountries, c.addedCountries)
    }

    /// A see-through fan of triangles must come out as one even colour: no seams, no doubles.
    func testSoftRendererHasNoSeams() throws {
        var scene = try maker(VideoSettings()).scene(at: 1)
        scene.sky = []; scene.tiles = []; scene.model = []; scene.sticker = nil
        scene.haze = RGB(0x000000)
        let color = SIMD4<Float>(0.5, 0.25, 0, 0.5), n = 23
        func rim(_ k: Int) -> SIMD4<Float> {
            let a = Float(k % n) / Float(n) * 2 * .pi
            return SIMD4(cos(a) * 3.1, sin(a) * 2.7, 0.5, 1) * (1 + Float(k % n % 5))
        }
        scene.line = (0..<n).flatMap { [SIMD4<Float>(0.137, -0.071, 0.5, 1), rim($0), rim($0 + 1)].map { ColorVertex(position: $0, color: color) } }
        let w = 203, h = 151
        var out = [UInt8](repeating: 9, count: w * h * 4)
        SoftRenderer(width: w, height: h).draw(scene, land: TerrainMap(), sticker: nil, into: &out, bytesPerRow: w * 4) { _ in nil }
        for i in stride(from: 0, to: out.count, by: 4) { XCTAssertEqual(Array(out[i..<(i + 4)]), [0, 64, 128, 255]); if out[i + 2] != 128 { break } }
        // A half-covered pixel is half as bright, and what's behind the depth of something else is hidden.
        func quad(_ x0: Float, _ x1: Float, _ z: Float, _ c: SIMD4<Float>) -> [ColorVertex] {
            [(x0, -1), (x1, -1), (x0, 1), (x0, 1), (x1, -1), (x1, 1)].map { ColorVertex(position: SIMD4($0.0, $0.1, z, 1), color: c) }
        }
        scene.line = []
        scene.model = quad(-1, 0.25, 0.4, SIMD4(1, 1, 1, 1)) + quad(-1, 1, 0.6, SIMD4(0, 0, 1, 1))
        var row = [UInt8](repeating: 0, count: 4 * 4 * 4)
        SoftRenderer(width: 4, height: 4).draw(scene, land: TerrainMap(), sticker: nil, into: &row, bytesPerRow: 16) { _ in nil }
        XCTAssertEqual(Array(row[0..<4]), [255, 255, 255, 255])
        XCTAssertEqual(Array(row[8..<12]), [255, 128, 128, 255])
        XCTAssertEqual(Array(row[12..<16]), [255, 0, 0, 255])
    }

    func testSoftRendererReadsPictures() throws {
        // A checkerboard seen from far away is grey, not noise.
        let n = 1024
        let board = (0..<n * n).flatMap { ($0 / n + $0 % n) % 2 == 0 ? [UInt8](repeating: 255, count: 4) : [0, 0, 0, 255] }
        let picture = PictureData(width: n, height: n, bgra: board, bytesPerRow: n * 4)
        XCTAssertEqual(picture.levels.count, 11)
        var s = VideoSettings()
        s.camera = .overview; s.sky = .day; s.mapStyle = .satellite; s.marker = .none; s.showAhead = false; s.borders = .none
        let m = try maker(s)
        var scene = m.scene(at: m.board.duration / 2)
        scene.line = []
        let w = Int(m.width), h = Int(m.height), renderer = SoftRenderer(width: w, height: h)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        renderer.draw(scene, land: TerrainMap(), sticker: nil, into: &out, bytesPerRow: w * 4) { _ in picture }
        let middle = out[(h / 2 * w + w / 2) * 4]
        XCTAssertTrue((90...170).contains(middle), "\(middle)")
        // Without any picture there's a plain colour, never a hole.
        renderer.draw(scene, land: TerrainMap(), sticker: nil, into: &out, bytesPerRow: w * 4) { _ in nil }
        XCTAssertEqual(out[(h / 2 * w + w / 2) * 4 + 3], 255)
        if ProcessInfo.processInfo.environment["SOFT_TIMES"] != nil {
            let full = SoftRenderer(width: 1080, height: 1920)
            var buffer = [UInt8](repeating: 0, count: 1080 * 1920 * 4)
            for f in [0.02, 0.2, 0.5, 0.98] {
                let scene = m.scene(at: m.board.duration * f), began = Date()
                for _ in 0..<5 { full.draw(scene, land: TerrainMap(), sticker: nil, into: &buffer, bytesPerRow: 1080 * 4) { _ in picture } }
                print("SOFT \(f): \(Int(Date().timeIntervalSince(began) * 200)) ms")
            }
        }
    }

    func testGuessingCanBeTurnedOff() throws {
        let route = try XCTUnwrap(Route(try document()))
        var s = VideoSettings()
        XCTAssertTrue(Storyboard(route, .init(), s).models.contains(where: \.flies))
        s.automaticModel = false
        s.model = .bus
        // Stays off whichever look is chosen.
        for p in VideoPreset.allCases {
            p.apply(to: &s)
            let board = Storyboard(route, .init(), s, Journey(route, Self.countries, .init(route, .init(), s)))
            XCTAssertEqual(Set(board.models), [.bus])
            XCTAssertEqual(board.total(.flights)?.value, "0")
        }
        var c = RouteChoices()
        c.legs[route.legs[0].id] = .init(model: .ship, seconds: 2)
        c.legs[route.legs[1].id] = .init(model: .train)
        XCTAssertEqual(c.ownModels, 2)
        c.clearModels()
        XCTAssertEqual(c.legs, [route.legs[0].id: .init(seconds: 2)])
    }

    func testSixtyFramesASecond() throws {
        var s = VideoSettings()
        let half = try maker(s).board
        s.fps = 60
        let full = try maker(s).board
        XCTAssertEqual(full.duration, half.duration)
        XCTAssertEqual(Double(full.frameCount), Double(half.frameCount) * 2, accuracy: 1)
        // The frames in between are new ones, not repeats.
        let t = full.legStarts[1] + full.legTimes[1] / 2
        let x = (0..<4).map { full.camera(at: t + Double($0) / 60).x }
        for (a, b) in zip(x, x.dropFirst()) { XCTAssertNotEqual(a, b) }
    }

    func testOwnSecondsAndZoom() throws {
        let d = try document()
        let route = try XCTUnwrap(Route(d))
        XCTAssertEqual(route.legs.count, 4)
        let plain = Storyboard(route, .init(), .init())
        var c = RouteChoices()
        c.legs[route.legs[1].id] = .init(model: .train, seconds: 1.5, zoom: 2)
        let board = Storyboard(route, c, .init())
        XCTAssertEqual(board.legTimes[1], 1.5, accuracy: 0.001)
        XCTAssertEqual(board.models[1], .train)
        for i in [0, 2, 3] { XCTAssertEqual(board.legTimes[i], plain.legTimes[i], accuracy: 0.001) }
        XCTAssertEqual(board.duration - plain.duration, 1.5 - plain.legTimes[1], accuracy: 0.05)
        let mid = { (b: Storyboard) in b.camera(at: b.legStarts[1] + b.legTimes[1] / 2).width }
        // Against the same seconds without the zoom: a faster leg shows more ground by itself.
        var unzoomed = c
        unzoomed.legs[route.legs[1].id]?.zoom = 1
        XCTAssertLessThan(mid(board), mid(Storyboard(route, unzoomed, .init())) * 0.8)
        // Kept when the file is read again and every id is new.
        let saved = try JSONDecoder().decode(RouteChoices.Saved.self, from: JSONEncoder().encode(c.saved(d, file: "a")))
        let again = try document()
        XCTAssertEqual(RouteChoices(saved, again).legs[try XCTUnwrap(Route(again)).legs[1].id], c.legs[route.legs[1].id])
    }

    func testPinDotOrNothing() throws {
        let route = try XCTUnwrap(Route(try document()))
        var c = RouteChoices()
        c.marks = [route.points[0].id: .nothing, route.points[1].id: .dot, route.points[2].id: .pin]
        var s = VideoSettings()
        s.pinStyle = .flag
        let pins = Storyboard(route, c, s).pins
        XCTAssertNil(pins[0].style)
        XCTAssertEqual(pins[1].style, .dot)
        XCTAssertNotEqual(pins[2].style, .dot)
        XCTAssertNotNil(pins[2].style)
        XCTAssertEqual(pins[3].style, .flag)
    }

    func testClipsCoverTheVideo() throws {
        let board = Storyboard(try XCTUnwrap(Route(try document())), .init(), .init()), clips = board.clips
        XCTAssertEqual(clips.count, 4)
        XCTAssertEqual(clips.first?.from, 0)
        XCTAssertEqual(try XCTUnwrap(clips.last).to, board.duration, accuracy: 1e-9)
        XCTAssertEqual(clips[1].title, "Madrid – Bangkok")
        for (a, b) in zip(clips, clips.dropFirst()) { XCTAssertEqual(a.to, b.from) }
    }

    func testCrossesTheDateLine() throws {
        // Tokyo to San Francisco goes east over the Pacific, not back round the world.
        let route = try XCTUnwrap(Route(try document()))
        XCTAssertGreaterThan(route.points[4].x, route.points[3].x)
        XCTAssertLessThan(route.points[4].x - route.points[3].x, Geo.world / 2)
    }

    func testTravellerStaysInTheFrame() throws {
        for p in VideoPreset.allCases {
            var s = VideoSettings()
            p.apply(to: &s)
            let m = try maker(s), b = m.board
            for k in 0...60 {
                let t = mix(b.settings.intro, b.travelEnd, Double(k) / 60), f = m.scene(at: t), (metres, leg) = b.metres(at: t), here = b.place(metres, leg: leg)
                let x = here.x + Geo.world * ((f.view.state.x - here.x) / Geo.world).rounded()
                guard s.camera == .follow else { continue }
                let q = try XCTUnwrap(f.view.screen(f.view.local(x, here.y, metres: here.lift)), p.title)
                XCTAssertTrue(q.x > 0 && q.x < f.view.width && q.y > 0 && q.y < f.view.height, "\(p.title) at \(t): \(q.x), \(q.y)")
            }
        }
    }

    func testNorthUpNeverTurns() throws {
        var s = VideoSettings()
        s.northUp = true
        let b = Storyboard(try XCTUnwrap(Route(try document())), .init(), s)
        for c in b.cameras { XCTAssertEqual(sin(c.heading), 0, accuracy: 1e-9) }
    }

    func testBallAndMapAgree() {
        for (lat, lon) in [(0.0, 0.0), (52.4, 4.9), (-33.9, 151.2), (64.1, -21.9)] {
            let p = Geo.project(lat, lon), q = CameraView.mapPlace(CameraView.direction(p.x, p.y))
            XCTAssertEqual(p.x, q.x, accuracy: 1)
            XCTAssertEqual(p.y, q.y, accuracy: 1)
        }
        // The middle of the picture is the place looked at, flat, round and in between.
        for width in [Geo.world / 5000, Geo.world / 400, Geo.world / 20, Geo.world] {
            let p = Geo.project(48.2, 16.4)
            let v = CameraView(CameraState(x: p.x, y: p.y, height: 0, width: width, heading: 0.7, tilt: 0.6, drop: 0), width: 1080, height: 1920, round: true)
            let q = v.screen(v.local(p.x, p.y))!
            XCTAssertEqual(q.x, 540, accuracy: 0.01)
            XCTAssertEqual(q.y, 960, accuracy: 0.01)
        }
    }

    func testSettingsFromAnotherVersion() {
        let s = VideoSettings.decode(Data(#"{"travel":40,"camera":"northUp","madeUp":1,"font":"poster","lineColor":255}"#.utf8))
        XCTAssertEqual(s.travel, 40)
        XCTAssertEqual(s.camera, .follow)
        XCTAssertEqual(s.font, .poster)
        XCTAssertEqual(s.lineColor, RGB(0x0000FF))
        XCTAssertEqual(VideoSettings.decode(Data("nonsense".utf8)), VideoSettings())
    }

    func testMapData() throws {
        let b = try borders()
        let fine = b.lines(.countries, step: 1), states = b.lines(.states, step: 1)
        XCTAssertGreaterThan(fine.count, 300)
        XCTAssertGreaterThan(states.count, 3000)
        let rough = b.lines(.countries, step: Geo.world / 2000)
        XCTAssertLessThan(rough.reduce(0) { $0 + $1.points.count } * 4, fine.reduce(0) { $0 + $1.points.count })
        for l in rough { XCTAssertEqual(l.points.count, l.directions.count) }
        for l in fine + states { XCTAssertTrue(l.box.minX >= 0 && l.box.maxX <= Geo.world && l.box.minY >= 0 && l.box.maxY <= Geo.world) }
        let all = try places().places
        XCTAssertTrue(all.contains { $0.isCountry && $0.name == "Portugal" })
        XCTAssertTrue(all.contains { !$0.isCountry && $0.name == "Bangkok" })
        XCTAssertNil(BorderLines(Data([1, 2, 3])))
        XCTAssertNil(BorderLines(Data("BRD1".utf8) + Data([255, 255, 255, 0, 9, 9])))
    }

    func testBadPictures() {
        XCTAssertNil(TerrainMap.decode(Data()))
        XCTAssertNil(TerrainMap.decode(Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0, 0, 0, 13])))
    }

    func testLongTripIsNotTooLong() throws {
        let stops: [(String, Double, Double)] = (0..<150).map { (i: Int) in
            let k = Double(i)
            return ("Stop \(i)", 40 + 10 * sin(k / 9), k * 0.5 - 20)
        }
        let points = stops.map { "<trkpt lat=\"\($0.1)\" lon=\"\($0.2)\"><name>\($0.0)</name></trkpt>" }.joined()
        let d = try GPXDocument(data: Data("<gpx version=\"1.1\"><trk><trkseg>\(points)</trkseg></trk></gpx>".utf8))
        var s = VideoSettings()
        s.suit(try XCTUnwrap(Route(d)))
        let m = try maker(s, .init(), d)
        XCTAssertLessThan(m.board.duration, 95)
        for k in 0...20 { check(m.scene(at: m.board.duration * Double(k) / 20), "long trip") }
    }

    /// Every file in the GPX_SAMPLES folder makes a video without falling over.
    func testSamples() throws {
        guard let folder = ProcessInfo.processInfo.environment["GPX_SAMPLES"] else { throw XCTSkip("Set GPX_SAMPLES to a folder of files.") }
        var made = 0
        for case let url as URL in FileManager.default.enumerator(at: URL(fileURLWithPath: folder), includingPropertiesForKeys: nil)! where url.pathExtension.lowercased() == "gpx" {
            guard let d = try? GPXDocument(data: Data(contentsOf: url)), let route = Route(d) else { continue }
            for p in [VideoPreset.trip, .race] {
                var s = VideoSettings()
                p.apply(to: &s)
                s.suit(route)
                let m = try maker(s, .init(), d)
                for f in [0, 0.2, 0.6, 1] { check(m.scene(at: m.board.duration * f), url.lastPathComponent) }
            }
            made += 1
        }
        print("VIDEOS \(made)")
        XCTAssertGreaterThan(made, 0)
    }
}
