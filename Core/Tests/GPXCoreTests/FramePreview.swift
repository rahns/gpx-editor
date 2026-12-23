import XCTest
@testable import GPXCore

/// Paints scenes with the app's own renderer for the background, so frames can be looked at on any computer. The map is
/// made up from the heights of the land.
struct FramePainter {
    let width: Int, height: Int
    private(set) var bytes: [UInt8]
    private let renderer: SoftRenderer
    static let side = 256

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        bytes = [UInt8](repeating: 0, count: width * height * 4)
        renderer = SoftRenderer(width: width, height: height)
    }

    static func picture(_ color: (Float, Float) -> SIMD3<Float>) -> PictureData {
        var out: [UInt8] = []
        out.reserveCapacity(side * side * 4)
        for y in 0..<side {
            for x in 0..<side {
                let c = color((Float(x) + 0.5) / Float(side), (Float(y) + 0.5) / Float(side))
                out += [UInt8(min(max(c.z, 0), 1) * 255), UInt8(min(max(c.y, 0), 1) * 255), UInt8(min(max(c.x, 0), 1) * 255), 255]
            }
        }
        return PictureData(width: side, height: side, bgra: out, bytesPerRow: side * 4)
    }

    /// A stand-in image: a red disc with an arrow, clear around it.
    static let sticker: PictureData = {
        var out: [UInt8] = []
        for y in 0..<200 {
            for x in 0..<200 {
                let dx = Float(x) / 200 - 0.5, v = Float(y) / 200, dy = v - 0.5
                out += dx * dx + dy * dy > 0.25 ? [0, 0, 0, 0] : abs(dx) < v * 0.4 - 0.05 && v < 0.75 ? [255, 255, 255, 255] : [51, 38, 230, 255]
            }
        }
        return PictureData(width: 200, height: 200, bgra: out, bytesPerRow: 800)
    }()

    mutating func paint(_ f: FrameScene, _ land: TerrainMap, map: (TileID, Float, Float) -> SIMD3<Float>) {
        var made: [TileID: PictureData] = [:]
        for t in f.tiles where made[t.pick.id] == nil { made[t.pick.id] = Self.picture { map(t.pick.id, $0, $1) } }
        let row = width * 4
        bytes.withUnsafeMutableBytes { renderer.draw(f, land: land, sticker: Self.sticker, into: $0.baseAddress!, bytesPerRow: row) { made[$0] } }
    }

    var ppm: Data {
        var d = Data("P6 \(width) \(height) 255\n".utf8)
        for i in stride(from: 0, to: bytes.count, by: 4) { d.append(contentsOf: [bytes[i + 2], bytes[i + 1], bytes[i]]) }
        return d
    }
}

enum RoughText {
    /// Good enough to lay text out where there are no fonts to ask.
    static func measure(_ font: VideoSettings.Font) -> @Sendable (String, Double, OverlayItem.Weight) -> Double { { s, size, w in
        (font == .wide ? 1.2 : font == .poster ? 0.72 : 1) * s.reduce(0) { $0 + ("il.,:' ".contains($1) ? 0.29 : "mwMW".contains($1) ? 0.88 : $1.isUppercase || $1.isNumber ? 0.64 : 0.56) } * size * (w == .heavy ? 1.05 : 1)
    } }
}

func svg(_ items: [OverlayItem], _ w: Int, _ h: Int, background: String, font: String) -> String {
    func ink(_ i: OverlayItem.Ink?, _ what: String) -> String {
        guard let i else { return "\(what)=\"none\"" }
        return "\(what)=\"#\(String(format: "%06x", i.color.hex))\" \(what)-opacity=\"\(i.alpha)\""
    }
    var s = "<svg xmlns='http://www.w3.org/2000/svg' width='\(w)' height='\(h)'><image href='\(background)' width='\(w)' height='\(h)'/>"
    for item in items {
        switch item {
        case .path(let p, let closed, let fill, let stroke, let width):
            s += "<path d='M" + p.map { "\($0.x) \($0.y)" }.joined(separator: "L") + (closed ? "Z" : "") + "' \(ink(fill, "fill")) \(ink(stroke, "stroke")) stroke-width='\(width)' stroke-linejoin='round'/>"
        case .circle(let x, let y, let r, let fill, let stroke, let width):
            s += "<circle cx='\(x)' cy='\(y)' r='\(max(r, 0))' \(ink(fill, "fill")) \(ink(stroke, "stroke")) stroke-width='\(width)'/>"
        case .box(let x, let y, let bw, let bh, let corner, let fill):
            s += "<rect x='\(x)' y='\(y)' width='\(bw)' height='\(bh)' rx='\(corner)' \(ink(fill, "fill"))/>"
        case .logo(let x, let y, let height, let i, _):
            s += "<text x='\(x)' y='\(y + height * 0.36)' font-family='modern' font-weight='600' font-size='\(height)' \(ink(i, "fill"))>◆Maps</text>"
        case .shade(let from, let to, let i):
            let id = "g\(s.count)", down = to > from
            s += "<defs><linearGradient id='\(id)' gradientUnits='userSpaceOnUse' x1='0' x2='0' y1='\(from)' y2='\(to)'><stop offset='0' stop-opacity='0'/><stop offset='1' stop-opacity='\(i.alpha)'/></linearGradient></defs><rect x='0' y='\(down ? from : 0)' width='\(w)' height='\(down ? Double(h) - from : from)' fill='url(#\(id))'/>"
        case .text(let t):
            let anchor = t.align == .left ? "start" : t.align == .right ? "end" : "middle"
            let weight = t.weight == .heavy ? 800 : t.weight == .semibold ? 600 : 400
            s += "<g transform='translate(\(t.x) \(t.y)) rotate(\(t.turn * 180 / .pi)) scale(\(t.mirrored ? -1 : 1) 1)'><text dominant-baseline='central' text-anchor='\(anchor)' font-family='\(font),Noto Color Emoji' font-weight='\(weight)' font-size='\(t.size)' \(ink(t.ink, "fill"))\(t.shadow ? " style='filter:drop-shadow(0 2px 5px rgba(0,0,0,.6))'" : "")>\(XMLText.encode(t.string))</text></g>"
        }
    }
    return s + "</svg>"
}

/// Paints frames to look at: `VIDEO_JOBS=jobs.json swift test --filter FramePreview`. Each job names a GPX file, the
/// settings that differ from the usual ones, and the moments wanted. With `VIDEO_TIMING=20` it times that many
/// frames instead.
final class FramePreview: XCTestCase {
    private struct Job: Decodable {
        let gpx: String
        let out: String
        let times: [Double]
        let short: Int
    }

    func testPaintJobs() throws {
        guard let path = ProcessInfo.processInfo.environment["VIDEO_JOBS"] else { throw XCTSkip("VIDEO_JOBS isn't set") }
        let data = try Data(contentsOf: URL(fileURLWithPath: path))
        let jobs = try JSONDecoder().decode([Job].self, from: data)
        let raw = try JSONSerialization.jsonObject(with: data) as! [[String: Any]]
        let only = ProcessInfo.processInfo.environment["VIDEO_ONLY"].flatMap { Int($0) }
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        let borders = try XCTUnwrap(BorderLines(Data(contentsOf: folder.appendingPathComponent("../../../App/Resources/borders.bin"))))
        let places = PlaceNames(try Data(contentsOf: folder.appendingPathComponent("../../../App/Resources/places.tsv")))
        let countries = try XCTUnwrap(CountryMap(Data(contentsOf: folder.appendingPathComponent("../../../App/Resources/countries.bin"))))
        let names = try Data(contentsOf: folder.appendingPathComponent("../../../App/Resources/names.tsv"))
        for (n, job) in jobs.enumerated() where only.map({ n % 4 == $0 }) ?? true {
            var settings = VideoSettings()
            if let p = (raw[n]["preset"] as? String).flatMap(VideoPreset.init) { p.apply(to: &settings) }
            var all = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as! [String: Any]
            all.merge(raw[n]["settings"] as? [String: Any] ?? [:]) { $1 }
            settings = VideoSettings.decode(try JSONSerialization.data(withJSONObject: all))
            let route = try XCTUnwrap(Route(try GPXDocument(data: Data(contentsOf: URL(fileURLWithPath: job.gpx)))))
            let land = TerrainMap()
            // As the app does for a file without elevations, if "heights" is set.
            var heights: [Double]?
            if raw[n]["heights"] as? Bool == true {
                let there = Storyboard.heightPlaces(route), need = Storyboard.heightTiles(there)
                for tile in need.tiles { if let h = Self.fetch(tile) { land.add(tile, h) } }
                heights = land.heights(there, z: need.zoom)
            }
            // "language" is like "de-DE".
            let local = (raw[n]["language"] as? String).flatMap { LocalNames(names, preferred: $0) }
            let board = Storyboard(route, RouteChoices(), settings, Journey(route, countries), heights: heights)
            let (w, h) = settings.size(shortSide: job.short)
            let maker = FrameMaker(board, land: land, borders: borders, places: local?.places(places, countries) ?? places, countries: countries, local: local, width: w, height: h, measure: RoughText.measure(settings.font))
            if let count = ProcessInfo.processInfo.environment["VIDEO_TIMING"].flatMap({ Int($0) }) {
                // Where the time goes in a stretch of frames, as when a video is made.
                var spent: [String: Double] = [:]
                func time<T>(_ what: String, _ f: () -> T) -> T {
                    let began = Date()
                    defer { spent[what, default: 0] += Date().timeIntervalSince(began) * 1000 }
                    return f()
                }
                let soft = SoftRenderer(width: w, height: h)
                var out = [UInt8](repeating: 0, count: w * h * 4)
                let grey = FramePainter.picture { _, _ in SIMD3(0.4, 0.5, 0.3) }
                for i in 0..<count {
                    let t = job.times[0] + Double(i) / 60
                    for tile in maker.landNeeded(at: t) where !land.has(tile) { if let h = Self.fetch(tile) { land.add(tile, h) } }
                    _ = time("needs") { maker.landNeeded(at: t) }
                    _ = time("tiles") { maker.tilesNeeded(at: t) }
                    let scene = time("scene") { maker.scene(at: t) }
                    time("soft") { soft.draw(scene, land: land, sticker: nil, into: &out, bytesPerRow: w * 4) { _ in grey } }
                    if i == 0 { time("meshes") { for x in scene.tiles where x.pick.id.z >= 6 { _ = TileMesh(x.pick.id, land) } } }
                    if i == count - 1 { print("TIMING \(job.out) \(w)x\(h): \(scene.tiles.count) tiles, relief \(scene.relief), " + spent.sorted { $0.key < $1.key }.map { "\($0.key) \(String(format: "%.1f", $0.value / ($0.key == "meshes" ? 1 : Double(count))))" }.joined(separator: ", ") + " ms") }
                }
                continue
            }
            print("JOB \(job.out): \(route.points.count) points, \(route.legs.count) legs \(board.models.prefix(8).map(\.rawValue)), \(board.duration) s, \(board.pins.count) pins")
            for t in job.times {
                let time = t < 0 ? board.duration + t : t
                for tile in maker.landNeeded(at: time) where !land.has(tile) { if let h = Self.fetch(tile) { land.add(tile, h) } }
                let began = Date()
                var scene = maker.scene(at: time)
                let ms = Date().timeIntervalSince(began) * 1000
                // The shapes as the graphics chip gets them; the text is added by whatever shows the picture.
                for case .shapes(let v) in OverlayMesh.build(scene.overlay, width: Double(w), height: Double(h)) { scene.model += v }
                scene.overlay = scene.overlay.filter { if case .text = $0 { true } else if case .logo = $0 { true } else { false } }
                // Hills to colour the made-up map with, where the scene itself has none.
                let paint = TerrainMap()
                for tile in Set(scene.tiles.map { $0.pick.id.ancestor(min($0.pick.id.z, 11)) }) { if let h = Self.fetch(tile) { paint.add(tile, h) } }
                var painter = FramePainter(width: w, height: h)
                painter.paint(scene, land) { id, u, v in
                    let x = id.minX + Double(u) * id.size, y = id.minY + Double(v) * id.size
                    if id.z < 4 {
                        // Whole continents: straight from the tile itself.
                        let h = Self.fetch(id)!
                        return h[min(Int(v * 256), 255) * 256 + min(Int(u * 256), 255)] <= 0 ? SIMD3(0.10, 0.22, 0.36) : SIMD3(0.42, 0.50, 0.33)
                    }
                    let m = Float(paint.height(x, y, z: min(id.z, 11)))
                    let e = Float(paint.height(x + id.size / 200, y + id.size / 200, z: min(id.z, 11)))
                    let slope = min(max((m - e) / Float(id.size / 200 / Geo.mapPointsPerMetre(45)) * 0.9, -0.35), 0.35)
                    var c = m <= 0 ? SIMD3<Float>(0.16, 0.30, 0.44) : SIMD3<Float>(0.32, 0.42, 0.25) + (SIMD3<Float>(0.86, 0.86, 0.86) - SIMD3<Float>(0.32, 0.42, 0.25)) * min(m / 3500, 1)
                    c *= 1 + slope
                    if settings.dark { c *= 0.4 }
                    let edge = min(u, v, 1 - u, 1 - v) < 0.004
                    return edge ? c * 0.8 : c
                }
                let name = "\(job.out)-\(String(format: "%05.1f", time))"
                try painter.ppm.write(to: URL(fileURLWithPath: name + ".ppm"))
                try Data(svg(scene.overlay, w, h, background: (name as NSString).lastPathComponent + ".png", font: settings.font.rawValue).utf8).write(to: URL(fileURLWithPath: name + ".svg"))
                print("FRAME \(name): \(scene.tiles.count) tiles, \(scene.line.count / 3) line, \(scene.model.count / 3) model, \(Int(ms)) ms")
            }
        }
    }

    private static var fetched: [TileID: [Float]] = [:]

    static func fetch(_ t: TileID) -> [Float]? {
        if let h = fetched[t] { return h }
        fetched[t] = load(t)
        return fetched[t]
    }

    private static func load(_ t: TileID) -> [Float]? {
        let folder = ProcessInfo.processInfo.environment["LAND_CACHE"] ?? NSTemporaryDirectory()
        let file = "\(folder)/\(t.z)-\(t.x)-\(t.y).png"
        if !FileManager.default.fileExists(atPath: file) {
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            p.arguments = ["-fsS", "-m", "20", "-o", file, "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(t.z)/\(t.x)/\(t.y).png"]
            try? p.run()
            p.waitUntilExit()
        }
        return (try? Data(contentsOf: URL(fileURLWithPath: file))).flatMap(TerrainMap.decode)
    }
}
