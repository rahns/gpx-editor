import XCTest
@testable import GPXCore

/// Paints a scene without a graphics chip, so frames can be looked at on any computer. It paints the same triangles
/// the app does; the map is made up from the heights of the land.
struct FramePainter {
    let width: Int, height: Int
    private(set) var pixels: [SIMD3<Float>]
    private var depth: [Float]

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
        pixels = [SIMD3<Float>](repeating: .zero, count: width * height)
        depth = [Float](repeating: 1, count: width * height)
    }

    private struct Corner { var p: SIMD4<Float>; var c: SIMD4<Float>; var uv: SIMD2<Float> = .zero }

    private mutating func triangle(_ t: [Corner], test: Bool, write: Bool, _ shade: (SIMD4<Float>, SIMD2<Float>, Float) -> SIMD4<Float>) {
        // Cut off what's behind the camera.
        var poly: [Corner] = []
        for i in 0..<3 {
            let a = t[i], b = t[(i + 1) % 3]
            if a.p.z >= 0 { poly.append(a) }
            if (a.p.z >= 0) != (b.p.z >= 0) {
                let f = a.p.z / (a.p.z - b.p.z)
                poly.append(Corner(p: a.p + (b.p - a.p) * f, c: a.c + (b.c - a.c) * f, uv: a.uv + (b.uv - a.uv) * f))
            }
        }
        guard poly.count > 2 else { return }
        for i in 1..<poly.count - 1 { fill([poly[0], poly[i], poly[i + 1]], test, write, shade) }
    }

    private mutating func fill(_ t: [Corner], _ test: Bool, _ write: Bool, _ shade: (SIMD4<Float>, SIMD2<Float>, Float) -> SIMD4<Float>) {
        let W = Float(width), H = Float(height)
        let s = t.map { SIMD3<Float>(($0.p.x / $0.p.w + 1) / 2 * W, (1 - $0.p.y / $0.p.w) / 2 * H, $0.p.z / $0.p.w) }
        let area = (s[1].x - s[0].x) * (s[2].y - s[0].y) - (s[2].x - s[0].x) * (s[1].y - s[0].y)
        guard abs(area) > 1e-6, area.isFinite else { return }
        let x0 = Int(max(0, min(s[0].x, s[1].x, s[2].x))), x1 = Int(min(W - 1, max(s[0].x, s[1].x, s[2].x)))
        let y0 = Int(max(0, min(s[0].y, s[1].y, s[2].y))), y1 = Int(min(H - 1, max(s[0].y, s[1].y, s[2].y)))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 {
            for x in x0...x1 {
                let px = Float(x) + 0.5, py = Float(y) + 0.5
                let a = ((s[1].x - px) * (s[2].y - py) - (s[2].x - px) * (s[1].y - py)) / area
                let b = ((s[2].x - px) * (s[0].y - py) - (s[0].x - px) * (s[2].y - py)) / area
                let c = 1 - a - b
                guard a >= 0, b >= 0, c >= 0 else { continue }
                let z = a * s[0].z + b * s[1].z + c * s[2].z, i = y * width + x
                if test, z > depth[i] || z < 0 || z > 1 { continue }
                let ia = a / t[0].p.w, ib = b / t[1].p.w, ic = c / t[2].p.w, w = 1 / (ia + ib + ic)
                let color = shade((t[0].c * ia + t[1].c * ib + t[2].c * ic) * w, (t[0].uv * ia + t[1].uv * ib + t[2].uv * ic) * w, w)
                pixels[i] = SIMD3(color.x, color.y, color.z) + pixels[i] * (1 - color.w)
                if write { depth[i] = z }
            }
        }
    }

    mutating func paint(_ f: FrameScene, _ land: TerrainMap, map: (TileID, Float, Float) -> SIMD3<Float>) {
        let haze = SIMD3<Float>(f.haze.vector)
        pixels = pixels.map { _ in haze }
        colors(f.sky, test: false, write: false)
        for t in f.tiles {
            let mesh = f.relief > 0 && t.pick.id.z >= 6 ? TileMesh(t.pick.id, land) : f.isRound ? TileMesh(round: t.pick.id) : .flat
            let m = t.matrix
            let corners = mesh.corners.map { c in
                let up = 1 + c.height * Float(f.ballHeight), b = f.ball
                return Corner(p: m.0 * c.u + m.1 * c.v + m.2 * c.height + m.3 + (b.0 * c.x + b.1 * c.y + b.2 * c.z) * up + b.3, c: SIMD4(repeating: 1 + (c.shade - 1) * Float(f.relief)), uv: SIMD2(c.u, c.v))
            }
            for k in stride(from: 0, to: mesh.triangles.count, by: 3) {
                triangle((0..<3).map { corners[Int(mesh.triangles[k + $0])] }, test: true, write: true) { c, uv, w in
                    let fog = min(max((w - Float(f.fog.start)) / Float(f.fog.end - f.fog.start), 0), 1)
                    let v = map(t.pick.id, uv.x, uv.y) * c.x * Float(f.light)
                    return SIMD4(v + (haze - v) * fog, 1)
                }
            }
        }
        colors(f.line, test: true, write: false)
        colors(f.model, test: true, write: true)
        if let k = f.sticker {
            // A stand-in image: a red disc with an arrow, clear around it.
            let c = zip(k.corners, [SIMD2<Float>(0, 0), SIMD2(1, 0), SIMD2(0, 1), SIMD2(1, 1)]).map { Corner(p: $0, c: .zero, uv: $1) }
            for t in [[c[0], c[1], c[2]], [c[1], c[3], c[2]]] {
                triangle(t, test: true, write: false) { _, uv, _ in
                    let d = uv - SIMD2(0.5, 0.5)
                    if (d * d).sum() > 0.25 { return .zero }
                    return abs(d.x) < uv.y * 0.4 - 0.05 && uv.y < 0.75 ? SIMD4(1, 1, 1, 1) : SIMD4(0.9, 0.15, 0.2, 1)
                }
            }
        }
    }

    private mutating func colors(_ v: [ColorVertex], test: Bool, write: Bool) {
        for k in stride(from: 0, to: v.count - 2, by: 3) {
            triangle((0..<3).map { Corner(p: v[k + $0].position, c: v[k + $0].color) }, test: test, write: write) { c, _, _ in c }
        }
    }

    var ppm: Data {
        var d = Data("P6 \(width) \(height) 255\n".utf8)
        for p in pixels { for v in [p.x, p.y, p.z] { d.append(UInt8(min(max(v, 0), 1) * 255)) } }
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
/// settings that differ from the usual ones, and the moments wanted.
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
        for (n, job) in jobs.enumerated() where only.map({ n % 4 == $0 }) ?? true {
            var settings = VideoSettings()
            if let p = (raw[n]["preset"] as? String).flatMap(VideoPreset.init) { p.apply(to: &settings) }
            var all = try JSONSerialization.jsonObject(with: JSONEncoder().encode(settings)) as! [String: Any]
            all.merge(raw[n]["settings"] as? [String: Any] ?? [:]) { $1 }
            settings = VideoSettings.decode(try JSONSerialization.data(withJSONObject: all))
            let route = try XCTUnwrap(Route(try GPXDocument(data: Data(contentsOf: URL(fileURLWithPath: job.gpx)))))
            let board = Storyboard(route, RouteChoices(), settings, Journey(route, countries))
            let (w, h) = settings.size(shortSide: job.short)
            let land = TerrainMap()
            let maker = FrameMaker(board, land: land, borders: borders, places: places, countries: countries, width: w, height: h, measure: RoughText.measure(settings.font))
            print("JOB \(job.out): \(route.points.count) points, \(route.legs.count) legs \(board.models.prefix(8).map(\.rawValue)), \(board.duration) s, \(board.pins.count) pins")
            for t in job.times {
                let time = t < 0 ? board.duration + t : t
                for tile in maker.landNeeded(at: time) where !land.has(tile) { if let h = Self.fetch(tile) { land.add(tile, h) } }
                let began = Date()
                let scene = maker.scene(at: time)
                let ms = Date().timeIntervalSince(began) * 1000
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
