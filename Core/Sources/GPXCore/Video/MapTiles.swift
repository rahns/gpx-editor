import Foundation

/// A square of the map: the world is one square at zoom 0, four at zoom 1 and so on.
struct TileID: Hashable, Sendable {
    let z, x, y: Int

    var size: Double { Geo.world / Double(1 << z) }
    var minX: Double { Double(x) * size }
    var minY: Double { Double(y) * size }

    func ancestor(_ level: Int) -> TileID { level >= z ? self : TileID(z: level, x: x >> (z - level), y: y >> (z - level)) }

    static func containing(_ x: Double, _ y: Double, z: Int) -> TileID {
        let n = 1 << z, size = Geo.world / Double(n)
        let column = Int((x / size).rounded(.down)), row = Int((y / size).rounded(.down))
        return TileID(z: z, x: ((column % n) + n) % n, y: min(max(row, 0), n - 1))
    }
}

/// Heights of the land, kept as tiles. Safe to use from any thread.
final class TerrainMap: @unchecked Sendable {
    static let side = 256
    static let maxZoom = 13
    /// Below this zoom hills are too small to see.
    static let minZoom = 4

    private let lock = NSLock()
    private var tiles: [TileID: [Float]] = [:]
    private var used: [TileID: Int] = [:]
    private var clock = 0
    /// Goes up when heights arrive, so meshes made without them can be made again.
    private var count = 0

    var version: Int { lock.withLock { count } }

    func has(_ t: TileID) -> Bool { lock.withLock { tiles[t] != nil } }

    /// `heights` in metres, row by row from the north-west.
    func add(_ t: TileID, _ heights: [Float]) {
        guard heights.count == Self.side * Self.side else { return }
        lock.withLock {
            tiles[t] = heights
            clock += 1
            used[t] = clock
            count += 1
            guard tiles.count > 260 else { return }
            for (old, _) in used.sorted(by: { $0.value < $1.value }).prefix(60) { tiles[old] = nil; used[old] = nil }
        }
    }

    /// Heights from a tile in the "terrarium" format. The seabed counts as sea level.
    static func decode(_ png: Data) -> [Float]? {
        guard let image = PNGReader.read(png), image.width == side, image.height == side else { return nil }
        return (0..<side * side).map { i in
            let p = i * image.channels
            return max(0, Float(image.pixels[p]) * 256 + Float(image.pixels[p + 1]) + Float(image.pixels[p + 2]) / 256 - 32768)
        }
    }

    /// The height in metres at a place, from tiles of zoom `z` or, where those are missing, coarser ones.
    func height(_ x: Double, _ y: Double, z: Int) -> Double {
        lock.withLock { find(x, y, z).map { Self.sample($0.1, $0.0, x, y) } ?? 0 }
    }

    func heights(_ places: [(Double, Double)], z: Int) -> [Double] {
        lock.withLock { places.map { p in find(p.0, p.1, z).map { Self.sample($0.1, $0.0, p.0, p.1) } ?? 0 } }
    }

    /// Which tiles the shape of `t` is made from. The shape only changes when these do. It reaches a little past its own
    /// edges, so they're looked up at the corners.
    func sources(of t: TileID) -> [TileID?] {
        let out = t.size / Double(TileMesh.grid), left = t.minX - out, right = t.minX + t.size + out, top = t.minY - out, bottom = t.minY + t.size + out
        return lock.withLock { [(left, top), (right, top), (left, bottom), (right, bottom)].map { find($0.0, $0.1, t.z - 2)?.0 } }
    }

    private func find(_ x: Double, _ y: Double, _ z: Int) -> (TileID, [Float])? {
        guard z >= Self.minZoom else { return nil }
        var level = min(z, Self.maxZoom)
        let t = TileID.containing(x, y, z: level)
        while level >= Self.minZoom {
            let a = t.ancestor(level)
            if let h = tiles[a] {
                clock += 1
                used[a] = clock
                return (a, h)
            }
            level -= 1
        }
        return nil
    }

    private static func sample(_ h: [Float], _ t: TileID, _ x: Double, _ y: Double) -> Double {
        let wrapped = x - (x / Geo.world).rounded(.down) * Geo.world
        let u = clamp((wrapped - t.minX) / t.size * Double(side) - 0.5, 0, Double(side - 1))
        let v = clamp((y - t.minY) / t.size * Double(side) - 0.5, 0, Double(side - 1))
        let i = min(Int(u), side - 2), j = min(Int(v), side - 2)
        let f = u - Double(i), g = v - Double(j)
        let k = j * side + i
        return mix(mix(Double(h[k]), Double(h[k + 1]), f), mix(Double(h[k + side]), Double(h[k + side + 1]), f), g)
    }
}

/// The shape of one map tile. Positions are fractions of the tile, heights metres.
struct TileMesh: Sendable {
    struct Corner: Sendable {
        /// 0…1 from the tile's north-west corner.
        var u, v: Float
        var height: Float
        /// Light on the slope: 1 is flat ground.
        var shade: Float
        /// Where it is on the ball, as a direction from the centre.
        var x: Float = 0, y: Float = 0, z: Float = 0, spare: Float = 0
    }
    let corners: [Corner]
    let triangles: [UInt16]

    static let flat = TileMesh(corners: [Corner(u: 0, v: 0, height: 0, shade: 1), Corner(u: 1, v: 0, height: 0, shade: 1),
                                         Corner(u: 0, v: 1, height: 0, shade: 1), Corner(u: 1, v: 1, height: 0, shade: 1)],
                               triangles: [0, 2, 1, 1, 2, 3])

    static let grid = 40

    private init(corners: [Corner], triangles: [UInt16]) {
        self.corners = corners
        self.triangles = triangles
    }

    /// Level ground that can be wrapped round a ball.
    init(round t: TileID) {
        let n = 16
        var corners: [Corner] = []
        for j in 0...n { for i in 0...n { corners.append(Self.corner(t, Double(i) / Double(n), Double(j) / Double(n), 0, 1)) } }
        self.corners = corners
        triangles = Self.squares(n)
    }

    private static func corner(_ t: TileID, _ u: Double, _ v: Double, _ height: Double, _ shade: Double) -> Corner {
        let d = SIMD3<Float>(CameraView.direction(t.minX + u * t.size, t.minY + v * t.size))
        return Corner(u: Float(u), v: Float(v), height: Float(height), shade: Float(shade), x: d.x, y: d.y, z: d.z)
    }

    private static func squares(_ n: Int) -> [UInt16] {
        var out: [UInt16] = []
        func index(_ i: Int, _ j: Int) -> UInt16 { UInt16(j * (n + 1) + i) }
        for j in 0..<n {
            for i in 0..<n { out += [index(i, j), index(i, j + 1), index(i + 1, j), index(i + 1, j), index(i, j + 1), index(i + 1, j + 1)] }
        }
        return out
    }

    /// Land in 3D, with a skirt hanging from the edges to hide cracks between tiles of different zooms.
    init(_ t: TileID, _ land: TerrainMap) {
        let n = Self.grid, side = n + 3
        let step = t.size / Double(n)
        var places: [(Double, Double)] = []
        for j in -1...n + 1 { for i in -1...n + 1 { places.append((t.minX + Double(i) * step, t.minY + Double(j) * step)) } }
        let h = land.heights(places, z: t.z - 2)
        let metres = step / Geo.mapPointsPerMetre(Geo.unproject(t.minX, t.minY + t.size / 2).lat)
        func at(_ i: Int, _ j: Int) -> Double { h[(j + 1) * side + i + 1] }

        var corners: [Corner] = []
        let light = unit(V3(-0.5, 0.6, 0.75))
        for j in 0...n {
            for i in 0...n {
                let normal = unit(V3(at(i - 1, j) - at(i + 1, j), at(i, j + 1) - at(i, j - 1), 2 * metres))
                corners.append(Self.corner(t, Double(i) / Double(n), Double(j) / Double(n), at(i, j), clamp(dot(normal, light) / light.z, 0.35, 1.35)))
            }
        }
        var triangles = Self.squares(n)
        func index(_ i: Int, _ j: Int) -> UInt16 { UInt16(j * (n + 1) + i) }
        let drop = Float(metres * 3)
        let edges = [(0..<n).map { (index($0, 0), index($0 + 1, 0)) }, (0..<n).map { (index($0, n), index($0 + 1, n)) },
                     (0..<n).map { (index(0, $0), index(0, $0 + 1)) }, (0..<n).map { (index(n, $0), index(n, $0 + 1)) }]
        for (a, b) in edges.joined() {
            let k = UInt16(corners.count)
            for var c in [corners[Int(a)], corners[Int(b)]] {
                c.height -= drop
                corners.append(c)
            }
            triangles += [a, k, b, b, k, k + 1]
        }
        self.corners = corners
        self.triangles = triangles
    }
}

/// Picks the map tiles a camera needs: sharp ones close by, coarser ones far away.
enum TilePicker {
    struct Pick: Hashable, Sendable {
        let id: TileID
        /// Which copy of the world it's in: the map repeats sideways past the date line.
        let copy: Int
    }

    static let maxZoom = 18
    static let minZoom = 2

    /// `detail`: how many pixels a tile may cover, along one side, before it's split in four.
    static func pick(_ v: CameraView, detail: Double, tallest: Double, limit: Int = 60) -> [Pick] {
        var detail = detail
        while true {
            if let picks = attempt(v, detail, tallest, limit) { return picks }
            detail *= 1.25
        }
    }

    static func fog(_ v: CameraView) -> (start: Double, end: Double) {
        (v.distance * 3.5, v.distance * 9)
    }

    private static func attempt(_ v: CameraView, _ detail: Double, _ tallest: Double, _ limit: Int) -> [Pick]? {
        var out: [Pick] = []
        let end = fog(v).end
        let halfW = v.width / 2 / v.focal, halfH = v.height / 2 / v.focal, shift = v.state.drop * halfH
        // The four sides of the view, as directions pointing inwards.
        let sides = [v.right + v.forward * halfW, -v.right + v.forward * halfW,
                     v.above + v.forward * (halfH - shift), -v.above + v.forward * (halfH + shift)]

        func visit(_ id: TileID, _ copy: Int) -> Bool {
            if v.globe > 0 { return visitBall(id) }
            let size = id.size
            let west = id.minX + Double(copy) * Geo.world - v.state.x, north = v.state.y - id.minY
            let lo = V3(west, north - size, 0), hi = V3(west + size, north, tallest * v.up)
            for n in sides {
                // The corner furthest in that direction; if even that is outside, all of it is.
                let p = V3(n.x > 0 ? hi.x : lo.x, n.y > 0 ? hi.y : lo.y, n.z > 0 ? hi.z : lo.z)
                if dot(p - v.eye, n) < 0 { return true }
            }
            let near = V3(clamp(v.eye.x, lo.x, hi.x), clamp(v.eye.y, lo.y, hi.y), clamp(v.eye.z, lo.z, hi.z))
            let away = max(length(of: near - v.eye), v.distance * 0.05)
            if away > end { return true }
            if id.z < minZoom || (id.z < maxZoom && size / away * v.focal > detail * (1 + max(0, away / v.distance - 1.2) * 0.3)) {
                for j in 0...1 { for i in 0...1 {
                    if !visit(TileID(z: id.z + 1, x: id.x * 2 + i, y: id.y * 2 + j), copy) { return false }
                } }
                return true
            }
            out.append(Pick(id: id, copy: copy))
            return out.count <= limit
        }
        func visitBall(_ id: TileID) -> Bool {
            let n = id.z < 3 ? 6 : 3, step = id.size / Double(n - 1)
            // The nearest copy, for the part that's still flat.
            let copy = Int(((v.state.x - id.minX - id.size / 2) / Geo.world).rounded())
            let shift = Double(copy) * Geo.world
            var lo = V3(repeating: .infinity), hi = -lo
            var faces = id.z < 3, places: [V3] = []
            for j in 0..<n {
                for i in 0..<n {
                    let x = id.minX + shift + Double(i) * step, y = id.minY + Double(j) * step
                    let p = v.local(x, y)
                    places.append(p)
                    lo = pointwiseMin(lo, p)
                    hi = pointwiseMax(hi, p)
                    if !faces { faces = dot(v.axes(x, y).up, v.eye - p) > 0 }
                }
            }
            guard faces else { return true }
            hi.z += tallest * v.up
            for n in sides {
                let p = V3(n.x > 0 ? hi.x : lo.x, n.y > 0 ? hi.y : lo.y, n.z > 0 ? hi.z : lo.z)
                if dot(p - v.eye, n) < 0 { return true }
            }
            let near = V3(clamp(v.eye.x, lo.x, hi.x), clamp(v.eye.y, lo.y, hi.y), clamp(v.eye.z, lo.z, hi.z))
            let away = max(length(of: near - v.eye), v.distance * 0.05)
            if away > end { return true }
            let half = n / 2
            let size = max(length(of: places[half * n + n - 1] - places[half * n]), length(of: places[(n - 1) * n + half] - places[half]))
            if id.z < minZoom || (id.z < maxZoom && size / away * v.focal > detail * (1 + max(0, away / v.distance - 1.2) * 0.3)) {
                for j in 0...1 { for i in 0...1 {
                    if !visitBall(TileID(z: id.z + 1, x: id.x * 2 + i, y: id.y * 2 + j)) { return false }
                } }
                return true
            }
            out.append(Pick(id: id, copy: copy))
            return out.count <= limit
        }
        if v.globe > 0 { return visitBall(TileID(z: 0, x: 0, y: 0)) ? out : nil }
        let home = Int((v.state.x / Geo.world).rounded(.down))
        for copy in home - 1...home + 1 { if !visit(TileID(z: 0, x: 0, y: 0), copy) { return nil } }
        return out
    }
}
