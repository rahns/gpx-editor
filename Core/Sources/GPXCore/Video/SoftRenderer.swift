import Foundation

/// A picture with its smaller copies, as 32-bit BGRA with the colour multiplied by its alpha.
final class PictureData: @unchecked Sendable {
    struct Level { let width: Int, height: Int, pixels: UnsafeMutablePointer<SIMD4<UInt8>> }
    /// From full size down to a single pixel.
    let levels: [Level]
    /// The same, for reading from many threads: each look into the array would count a reference, and they'd wait for each other.
    fileprivate let table: UnsafeMutablePointer<Level>

    var width: Int { levels[0].width }
    var height: Int { levels[0].height }

    init(width: Int, height: Int, bgra: UnsafeRawPointer, bytesPerRow: Int) {
        let first = Level(width: width, height: height, pixels: .allocate(capacity: width * height))
        for y in 0..<height { memcpy(first.pixels + y * width, bgra + y * bytesPerRow, width * 4) }
        var levels = [first]
        while let l = levels.last, l.width > 1 || l.height > 1 { levels.append(Self.half(l)) }
        self.levels = levels
        table = .allocate(capacity: levels.count)
        table.initialize(from: levels, count: levels.count)
    }

    deinit {
        for l in levels { l.pixels.deallocate() }
        table.deallocate()
    }

    private static func half(_ l: Level) -> Level {
        let w = max(l.width / 2, 1), h = max(l.height / 2, 1)
        let out = Level(width: w, height: h, pixels: .allocate(capacity: w * h))
        let right = l.width > 1 ? 1 : 0, below = l.height > 1 ? l.width : 0
        for y in 0..<h {
            for x in 0..<w {
                let p = l.pixels + min(y * 2, l.height - 1) * l.width + min(x * 2, l.width - 1)
                let sum = SIMD4<UInt16>(truncatingIfNeeded: p[0]) &+ SIMD4<UInt16>(truncatingIfNeeded: p[right])
                    &+ SIMD4<UInt16>(truncatingIfNeeded: p[below]) &+ SIMD4<UInt16>(truncatingIfNeeded: p[below + right])
                out.pixels[y * w + x] = SIMD4<UInt8>(truncatingIfNeeded: (sum &+ 2) &>> 2)
            }
        }
        return out
    }
}

/// Paints a `FrameScene` with the processor alone, the way the graphics chip does it: an iPhone app may not use that
/// chip once it's in the background. Text and pins aren't painted here.
/// Not thread-safe itself, but it uses every core.
final class SoftRenderer {
    let width: Int, height: Int
    private var meshes: [TileID: (sources: [TileID?], mesh: TileMesh)] = [:]
    private static let band = 48

    init(width: Int, height: Int) {
        self.width = width
        self.height = height
    }

    /// Corners on the screen: x, y, depth and 1/w, and what's spread between them (a colour, or u, v and light).
    private struct Triangle {
        var a, b, c: SIMD4<Float>
        var fa, fb, fc: SIMD4<Float>
    }

    private struct Picture {
        let data: PictureData?
        /// Which part of it: where it starts, and how much.
        let part: SIMD3<Float>
    }

    private struct Batch {
        var triangles: [Triangle] = []
        var top = Float.infinity, bottom = -Float.infinity
        var picture: Picture?
        var isSticker = false
        var tests = true, writes = false
    }

    private struct Look {
        let haze: SIMD4<Float>
        let light, relief, fogStart, fogScale: Float
    }

    /// `base` is 32-bit BGRA. `picture` gives a tile's picture and is only called on this thread.
    func draw(_ f: FrameScene, land: TerrainMap, sticker: PictureData?, into base: UnsafeMutableRawPointer, bytesPerRow: Int, picture: (TileID) -> PictureData?) {
        let haze = SIMD3<Float>(f.haze.vector)
        let look = Look(haze: SIMD4(haze.z, haze.y, haze.x, 1), light: Float(f.light), relief: Float(f.relief),
                        fogStart: Float(f.fog.start), fogScale: f.fog.end > f.fog.start ? 1 / Float(f.fog.end - f.fog.start) : 0)
        // What to do for each batch, in the order it's painted.
        var jobs: [() -> Batch] = []
        func colors(_ v: [ColorVertex], tests: Bool, writes: Bool) {
            for from in stride(from: 0, to: v.count - 2, by: 9000) {
                jobs.append { [self] in batch(v, from, min(from + 9000, v.count - v.count % 3), tests, writes) }
            }
        }
        colors(f.sky, tests: false, writes: false)
        for tile in f.tiles {
            let mesh = mesh(tile.pick.id, f, land), picture = find(tile.pick.id, picture)
            jobs.append { [self] in batch(tile, mesh, picture, f, look) }
        }
        colors(f.line, tests: true, writes: false)
        colors(f.model, tests: true, writes: true)
        if let shape = f.sticker, shape.corners.count == 4, let sticker { jobs.append { [self] in batch(shape, sticker) } }

        var batches = [Batch](repeating: Batch(), count: jobs.count)
        let count = jobs.count
        batches.withUnsafeMutableBufferPointer { out in
            nonisolated(unsafe) let out = out, jobs = jobs
            DispatchQueue.concurrentPerform(iterations: count) { out[$0] = jobs[$0]() }
        }
        let bands = (height + Self.band - 1) / Self.band
        nonisolated(unsafe) let target = base
        let done = batches
        DispatchQueue.concurrentPerform(iterations: bands) { n in
            let band = Band(width: width, top: n * Self.band, bottom: min((n + 1) * Self.band, height), clear: look.haze)
            for b in done where b.bottom >= Float(band.top) && b.top <= Float(band.bottom) { band.paint(b, look) }
            band.finish(into: target, bytesPerRow)
        }
    }

    // MARK: Gathering triangles

    /// The tile's own picture or, without it, part of a coarser one.
    private func find(_ id: TileID, _ picture: (TileID) -> PictureData?) -> Picture {
        var z = id.z
        while z >= TilePicker.minZoom {
            let a = id.ancestor(z)
            if let p = picture(a) {
                let n = 1 << (id.z - z), size = 1 / Float(n)
                return Picture(data: p, part: SIMD3(Float(id.x - a.x * n) * size, Float(id.y - a.y * n) * size, size))
            }
            z -= 1
        }
        return Picture(data: nil, part: SIMD3(0, 0, 1))
    }

    private func mesh(_ id: TileID, _ f: FrameScene, _ land: TerrainMap) -> TileMesh {
        let hilly = f.relief > 0 && id.z >= TerrainMap.minZoom + 2
        guard hilly || f.isRound else { return .flat }
        let sources = hilly ? land.sources(of: id) : []
        if let m = meshes[id], m.sources == sources { return m.mesh }
        if meshes.count > 300 { meshes = [:] }
        let made = hilly ? TileMesh(id, land) : TileMesh(round: id)
        meshes[id] = (sources, made)
        return made
    }

    private struct Corner { var p: SIMD4<Float>, f: SIMD4<Float> }

    private func add(_ a: Corner, _ b: Corner, _ c: Corner, to out: inout Batch) {
        if a.p.z >= 0, b.p.z >= 0, c.p.z >= 0 {
            place(a, b, c, &out)
        } else if a.p.z >= 0 || b.p.z >= 0 || c.p.z >= 0 {
            // Cut off what's behind the camera.
            var poly: [Corner] = []
            for (a, b) in [(a, b), (b, c), (c, a)] {
                if a.p.z >= 0 { poly.append(a) }
                if (a.p.z >= 0) != (b.p.z >= 0) {
                    let k = a.p.z / (a.p.z - b.p.z)
                    poly.append(Corner(p: a.p + (b.p - a.p) * k, f: a.f + (b.f - a.f) * k))
                }
            }
            for i in 1..<max(poly.count - 1, 1) where poly.count > 2 { place(poly[0], poly[i], poly[i + 1], &out) }
        }
    }

    private func place(_ a: Corner, _ b: Corner, _ c: Corner, _ out: inout Batch) {
        func screen(_ p: SIMD4<Float>) -> SIMD4<Float> {
            let k = 1 / p.w
            return SIMD4((p.x * k + 1) / 2 * Float(width), (1 - p.y * k) / 2 * Float(height), p.z * k, k)
        }
        guard a.p.w > 0, b.p.w > 0, c.p.w > 0 else { return }
        let s = screen(a.p), t = screen(b.p), u = screen(c.p)
        let left = min(s.x, t.x, u.x), right = max(s.x, t.x, u.x), top = min(s.y, t.y, u.y), bottom = max(s.y, t.y, u.y)
        guard right >= 0, left <= Float(width), bottom >= 0, top <= Float(height), (right - left).isFinite, (bottom - top).isFinite else { return }
        out.top = min(out.top, top)
        out.bottom = max(out.bottom, bottom)
        out.triangles.append(Triangle(a: s, b: t, c: u, fa: a.f, fb: b.f, fc: c.f))
    }

    private func batch(_ v: [ColorVertex], _ from: Int, _ to: Int, _ tests: Bool, _ writes: Bool) -> Batch {
        var out = Batch(tests: tests, writes: writes)
        out.triangles.reserveCapacity((to - from) / 3)
        func corner(_ i: Int) -> Corner { let c = v[i].color; return Corner(p: v[i].position, f: SIMD4(c.z, c.y, c.x, c.w)) }
        for k in stride(from: from, to: to, by: 3) { add(corner(k), corner(k + 1), corner(k + 2), to: &out) }
        return out
    }

    private func batch(_ t: FrameScene.Tile, _ mesh: TileMesh, _ picture: Picture, _ f: FrameScene, _ look: Look) -> Batch {
        var out = Batch(picture: picture, tests: true, writes: true)
        let m = t.matrix, b = f.ball, rise = Float(f.ballHeight)
        let corners = mesh.corners.map { c -> Corner in
            let flat = m.0 * c.u + m.1 * c.v + m.2 * c.height + m.3
            let ball = (b.0 * c.x + b.1 * c.y + b.2 * c.z) * (1 + c.height * rise) + b.3
            return Corner(p: flat + ball, f: SIMD4(picture.part.x + c.u * picture.part.z, picture.part.y + c.v * picture.part.z, 1 + (c.shade - 1) * look.relief, 1))
        }
        for k in stride(from: 0, to: mesh.triangles.count, by: 3) {
            add(corners[Int(mesh.triangles[k])], corners[Int(mesh.triangles[k + 1])], corners[Int(mesh.triangles[k + 2])], to: &out)
        }
        return out
    }

    private func batch(_ s: FrameScene.Sticker, _ picture: PictureData) -> Batch {
        var out = Batch(picture: Picture(data: picture, part: SIMD3(0, 0, 1)), isSticker: true, tests: true, writes: false)
        let c = (0..<4).map { Corner(p: s.corners[$0], f: SIMD4(Float($0 & 1), Float($0 >> 1), 1, 1)) }
        add(c[0], c[1], c[2], to: &out)
        add(c[1], c[3], c[2], to: &out)
        return out
    }

    // MARK: Painting

    /// A strip of the picture, painted by one core. Each pixel has four samples, like on the graphics chip, but they're
    /// only kept apart where an edge runs through.
    private final class Band {
        let width: Int, top: Int, bottom: Int
        private let whole: UnsafeMutablePointer<SIMD4<Float>>
        private let samples: UnsafeMutablePointer<SIMD4<Float>>
        private let split: UnsafeMutablePointer<Bool>
        private let depth: UnsafeMutablePointer<SIMD4<Float>>
        private static let sx = SIMD4<Float>(0.375, 0.875, 0.125, 0.625), sy = SIMD4<Float>(0.125, 0.375, 0.625, 0.875)

        init(width: Int, top: Int, bottom: Int, clear: SIMD4<Float>) {
            self.width = width
            self.top = top
            self.bottom = bottom
            let n = width * (bottom - top)
            whole = .allocate(capacity: n)
            samples = .allocate(capacity: n * 4)
            split = .allocate(capacity: n)
            depth = .allocate(capacity: n)
            whole.initialize(repeating: clear, count: n)
            split.initialize(repeating: false, count: n)
            depth.initialize(repeating: SIMD4(repeating: 1), count: n)
        }

        deinit {
            whole.deallocate()
            samples.deallocate()
            split.deallocate()
            depth.deallocate()
        }

        /// A value that changes evenly over the screen.
        private struct Slope { var at: Float, dx: Float, dy: Float }

        /// One side of a triangle: inside is above 0. The same side of the neighbouring triangle gives exactly the
        /// opposite, so there's never a gap or an overlap between two.
        private struct Side {
            let dx: Float, dy: Float, at: Double, ends: Bool

            init(_ p: SIMD4<Float>, _ q: SIMD4<Float>, _ sign: Double) {
                let px = Double(p.x), py = Double(p.y), qx = Double(q.x), qy = Double(q.y)
                let a = (py - qy) * sign, b = (qx - px) * sign
                dx = Float(a)
                dy = Float(b)
                at = (px * qy - qx * py) * sign
                ends = a > 0 || (a == 0 && b > 0)
            }
        }

        func paint(_ batch: Batch, _ look: Look) {
            batch.triangles.withUnsafeBufferPointer { all in
                for i in all.indices {
                    let t = all[i]
                    let low = min(t.a.y, t.b.y, t.c.y), high = max(t.a.y, t.b.y, t.c.y)
                    if high < Float(top) || low > Float(bottom) { continue }
                    paint(t, max(top, Int(max(low, 0))), min(bottom - 1, Int(min(high, Float(bottom)))), batch, look)
                }
            }
        }

        @inline(__always) private func paint(_ t: Triangle, _ y0: Int, _ y1: Int, _ batch: Batch, _ look: Look) {
            let abx = Double(t.b.x) - Double(t.a.x), aby = Double(t.b.y) - Double(t.a.y)
            let acx = Double(t.c.x) - Double(t.a.x), acy = Double(t.c.y) - Double(t.a.y)
            let area = abx * acy - acx * aby
            guard y0 <= y1, abs(area) > 1e-9 else { return }
            let sign: Double = area > 0 ? 1 : -1
            let sides = (Side(t.a, t.b, sign), Side(t.b, t.c, sign), Side(t.c, t.a, sign))
            let left = max(0, Int(max(min(t.a.x, t.b.x, t.c.x), 0))), right = min(width - 1, Int(min(max(t.a.x, t.b.x, t.c.x), Float(width))))
            guard left <= right else { return }

            // How things change over the screen, starting from the first corner.
            let k = 1 / area
            let ux = Float(acy * k), uy = Float(-acx * k), vx = Float(-aby * k), vy = Float(abx * k)
            @inline(__always) func slope(_ a: Float, _ b: Float, _ c: Float) -> Slope { Slope(at: a, dx: (b - a) * ux + (c - a) * vx, dy: (b - a) * uy + (c - a) * vy) }
            let z = slope(t.a.z, t.b.z, t.c.z), w = slope(t.a.w, t.b.w, t.c.w)
            let fa = t.fa * t.a.w, fb = t.fb * t.b.w - fa, fc = t.fc * t.c.w - fa
            let fdx = fb * ux + fc * vx, fdy = fb * uy + fc * vy
            let same = batch.picture == nil && t.fa == t.fb && t.fb == t.fc
            let zs = Self.sx * z.dx + Self.sy * z.dy
            let pixels = batch.picture?.data.map(Sampler.init)
            let grey = SIMD4<Float>(150, 140, 132, 255) / 255

            for y in y0...y1 {
                // Where the row starts, and which part of it can be inside.
                var from = left, to = right
                @inline(__always) func row(_ s: Side) -> SIMD4<Float> {
                    let start = SIMD4<Float>(repeating: Float(s.at + Double(s.dy) * Double(y))) + Self.sy * s.dy + Self.sx * s.dx
                    if s.dx > 0 {
                        let x = -start.max() / s.dx
                        if x > Float(from) { from = x > Float(to) ? to + 1 : max(from, Int(x) - 1) }
                    } else if s.dx < 0 {
                        let x = -start.max() / s.dx
                        if x < Float(to) { to = x < Float(from) - 2 ? from - 1 : min(to, Int(x) + 1) }
                    } else if start.max() < 0 { to = from - 1 }
                    return start
                }
                let e0 = row(sides.0), e1 = row(sides.1), e2 = row(sides.2)
                guard from <= to else { continue }
                let away = Float(y) - t.a.y
                var block = Int.min, sampling = Sampler.Way()
                for x in from...to {
                    let fx = Float(x)
                    let i0 = e0 + sides.0.dx * fx, i1 = e1 + sides.1.dx * fx, i2 = e2 + sides.2.dx * fx
                    var inside = (sides.0.ends ? i0 .>= 0 : i0 .> 0) .& (sides.1.ends ? i1 .>= 0 : i1 .> 0) .& (sides.2.ends ? i2 .>= 0 : i2 .> 0)
                    let n = (y - top) * width + x, across = fx - t.a.x
                    if batch.tests {
                        let at = SIMD4<Float>(repeating: z.at + z.dx * across + z.dy * away) + zs
                        inside = inside .& (at .<= depth[n])
                        if !any(inside) { continue }
                        if batch.writes { depth[n].replace(with: at, where: inside) }
                    } else if !any(inside) { continue }

                    let mx = across + 0.5, my = away + 0.5
                    var color: SIMD4<Float>
                    if same {
                        color = t.fa
                    } else {
                        let near = w.at + w.dx * mx + w.dy * my, back = 1 / near
                        color = (fa + fdx * mx + fdy * my) * back
                        if batch.picture != nil {
                            let light = color.z
                            if let pixels {
                                if x >> 3 != block {
                                    block = x >> 3
                                    let dx = (SIMD2(fdx.x, fdx.y) - SIMD2(color.x, color.y) * w.dx) * back
                                    let dy = (SIMD2(fdy.x, fdy.y) - SIMD2(color.x, color.y) * w.dy) * back
                                    sampling = pixels.way(dx, dy)
                                }
                                color = pixels.color(SIMD2(color.x, color.y), sampling)
                            } else { color = grey }
                            if !batch.isSticker {
                                color *= light * look.light
                                let fog = min(max((back - look.fogStart) * look.fogScale, 0), 1)
                                color += (look.haze - color) * fog
                                color = SIMD4(min(color.x, 1), min(color.y, 1), min(color.z, 1), 1)
                            }
                        }
                    }
                    blend(n, color, inside)
                }
            }
        }

        @inline(__always) private func blend(_ n: Int, _ color: SIMD4<Float>, _ inside: SIMDMask<SIMD4<Int32>>) {
            let rest = 1 - color.w
            if all(inside) {
                if !split[n] {
                    whole[n] = color + whole[n] * rest
                } else if rest <= 0 {
                    split[n] = false
                    whole[n] = color
                } else {
                    for k in 0..<4 { samples[n * 4 + k] = color + samples[n * 4 + k] * rest }
                }
                return
            }
            if !split[n] {
                split[n] = true
                for k in 0..<4 { samples[n * 4 + k] = whole[n] }
            }
            for k in 0..<4 where inside[k] { samples[n * 4 + k] = color + samples[n * 4 + k] * rest }
        }

        @inline(__always) private static func byte(_ v: Float) -> UInt8 { UInt8(truncatingIfNeeded: Int32(min(max(v, 0), 255))) }

        func finish(into base: UnsafeMutableRawPointer, _ bytesPerRow: Int) {
            for y in top..<bottom {
                let out = (base + y * bytesPerRow).assumingMemoryBound(to: SIMD4<UInt8>.self)
                for x in 0..<width {
                    let n = (y - top) * width + x, s = samples + n * 4
                    let c = (split[n] ? (s[0] + s[1] + s[2] + s[3]) * 0.25 : whole[n]) * 255 + 0.5
                    out[x] = SIMD4(Self.byte(c.x), Self.byte(c.y), Self.byte(c.z), 255)
                }
            }
        }
    }

    /// Reads a picture smoothly at any size, also when it's seen at a slant.
    private struct Sampler {
        /// How to read around one place: which two of the smaller copies, and how many times along the slant.
        struct Way { var level = 0, more: Float = 0, count = 1, step = SIMD2<Float>.zero, scale: Float = 1 / 255 }

        /// The picture itself is kept by its batch.
        private let levels: UnsafeMutablePointer<PictureData.Level>
        private let last: Int
        private let size: SIMD2<Float>

        init(_ d: PictureData) {
            levels = d.table
            last = d.levels.count - 1
            size = SIMD2(Float(d.width), Float(d.height))
        }

        func way(_ dx: SIMD2<Float>, _ dy: SIMD2<Float>) -> Way {
            let a = dx * size, b = dy * size
            let la = (a * a).sum().squareRoot(), lb = (b * b).sum().squareRoot()
            let long = max(la, lb), short = max(min(la, lb), 1e-6)
            guard long.isFinite, long > 0 else { return Way() }
            let n = long <= 1 ? 1 : min(max(Int((long / short).rounded()), 1), 6)
            let level = min(max(log2(long / Float(n)), 0), Float(last))
            return Way(level: Int(level), more: level - Float(Int(level)), count: n, step: (la > lb ? dx : dy) / Float(n), scale: 1 / Float(255 * n))
        }

        // Four channels at once in one whole number, 16 bits for each: many times faster than converting every pixel read.
        private static let lanes: UInt64 = 0x00FF_00FF_00FF_00FF

        @inline(__always) func color(_ p: SIMD2<Float>, _ way: Way) -> SIMD4<Float> {
            var sum: UInt64 = 0
            var x = p.x - way.step.x * (Float(way.count - 1) / 2), y = p.y - way.step.y * (Float(way.count - 1) / 2)
            let more = UInt64(way.more * 256), near = levels[way.level]
            let far = more > 8 ? levels[min(way.level + 1, last)] : near
            for _ in 0..<way.count {
                var c = Self.read(near, x, y)
                if more > 8 { c = ((c &* (256 &- more) &+ Self.read(far, x, y) &* more) &>> 8) & Self.lanes }
                sum &+= c
                x += way.step.x
                y += way.step.y
            }
            return SIMD4(Float(UInt32(truncatingIfNeeded: sum & 0xFFFF)), Float(UInt32(truncatingIfNeeded: (sum &>> 16) & 0xFFFF)),
                         Float(UInt32(truncatingIfNeeded: (sum &>> 32) & 0xFFFF)), Float(UInt32(truncatingIfNeeded: sum &>> 48))) * way.scale
        }

        @inline(__always) private static func spread(_ p: UInt32) -> UInt64 {
            var x = UInt64(p)
            x = (x | x &<< 16) & 0x0000_FFFF_0000_FFFF
            return (x | x &<< 8) & lanes
        }

        @inline(__always) private static func read(_ l: PictureData.Level, _ u: Float, _ v: Float) -> UInt64 {
            // In 256ths of a pixel.
            let x = Int32(min(max(u * Float(l.width) - 0.5, 0), Float(l.width - 1)) * 256), y = Int32(min(max(v * Float(l.height) - 0.5, 0), Float(l.height - 1)) * 256)
            let i = Int(x &>> 8), j = Int(y &>> 8), fx = UInt64(x & 255), fy = UInt64(y & 255)
            let right = i + 1 < l.width ? 1 : 0, below = j + 1 < l.height ? l.width : 0
            let k = UnsafeRawPointer(l.pixels).assumingMemoryBound(to: UInt32.self) + j * l.width + i
            let up = ((spread(k[0]) &* (256 &- fx) &+ spread(k[right]) &* fx) &>> 8) & lanes
            let down = ((spread(k[below]) &* (256 &- fx) &+ spread(k[below + right]) &* fx) &>> 8) & lanes
            return ((up &* (256 &- fy) &+ down &* fy) &>> 8) & lanes
        }
    }
}
