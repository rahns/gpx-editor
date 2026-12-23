import Foundation

/// A corner of a coloured triangle, already in the renderer's clip space. The colour is multiplied by its alpha.
struct ColorVertex: Sendable {
    var position: SIMD4<Float>
    var color: SIMD4<Float>
}

/// One picture of the video, worked out down to triangles and text: all that's left is to paint it, in this order.
struct FrameScene: Sendable {
    struct Tile: Sendable {
        let pick: TilePicker.Pick
        /// From (u, v, height in metres) on the tile to clip space, column by column.
        let matrix: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)
    }

    /// The person's own image, as a square from (0, 0) at its top left to (1, 1). In front of the map, and partly see-through.
    struct Sticker: Sendable {
        /// Clip space corners: top left, top right, bottom left, bottom right.
        let corners: [SIMD4<Float>]
    }

    let view: CameraView
    /// Behind everything: the colour of the haze, then the sky's gradient.
    var haze: RGB
    var sky: [ColorVertex] = []
    var tiles: [Tile] = []
    /// On a ball, this is added to each tile's own matrix: from a direction (x, y, z, 1) to clip space.
    var ball: (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>) = (.zero, .zero, .zero, .zero)
    var isRound = false
    /// How much further out a metre of height is on the ball, as a part of its radius.
    var ballHeight = 0.0
    /// Dims the map at night.
    var light = 1.0
    /// Distances from the camera between which the map fades into the haze.
    var fog: (start: Double, end: Double) = (0, 0)
    /// How much hills are shaded, 0…1.
    var relief = 0.0
    /// Hidden by hills in front, but doesn't hide anything itself.
    var line: [ColorVertex] = []
    /// Always in front of the map.
    var model: [ColorVertex] = []
    var sticker: Sticker?
    var overlay: [OverlayItem] = []
}

/// Works out the pictures of a storyboard.
struct FrameMaker: Sendable {
    let board: Storyboard
    let land: TerrainMap
    let width: Double
    let height: Double
    let measure: @Sendable (String, Double, OverlayItem.Weight) -> Double
    let borders: BorderLines
    let places: PlaceNames
    let countries: CountryMap
    /// Names in the phone's language, if they're wanted and it isn't English.
    let local: LocalNames?

    private var s: VideoSettings { board.settings }

    init(_ board: Storyboard, land: TerrainMap, borders: BorderLines = .none, places: PlaceNames = .none, countries: CountryMap = .none, local: LocalNames? = nil, width: Int, height: Int,
         measure: @escaping @Sendable (String, Double, OverlayItem.Weight) -> Double) {
        self.board = board
        self.land = land
        self.width = Double(width)
        self.height = Double(height)
        self.measure = measure
        self.borders = borders
        self.places = places
        self.countries = countries
        self.local = local
    }

    /// Always as for a 1080 video, so labels on the map come out the same in the preview. Plain pictures from above
    /// have no labels, and get sharper with the resolution when a full-quality map is asked for. The fast kind of video
    /// makes do with a quarter of the pictures, which still suits its size.
    private var detail: Double {
        let short = min(width, height)
        let reference = s.mapStyle == .satellite && !s.previewMap ? max(1080, Double(s.resolution)) : 1080
        return 1024 * 1.2 * short / reference * (s.previewMap ? 2 : 1)
    }

    /// Hills are worth fetching when there are no more than some hundred kilometres in view.
    private func hilly(_ c: CameraState) -> Bool { s.terrain && c.width < Geo.world / 40 }

    /// The zoom whose heights suit this camera.
    private func landZoom(_ c: CameraState) -> Int {
        let z = Int((log2(Geo.world / (c.width / 0.9))).rounded(.down))
        return min(max(z - 1, TerrainMap.minZoom), TerrainMap.maxZoom)
    }

    /// Height tiles to have ready before `scene(at:)`.
    func landNeeded(at t: Double) -> Set<TileID> {
        let c = board.camera(at: t)
        guard hilly(c) else { return [] }
        let v = CameraView(c, width: width, height: height, round: s.globe)
        var out: Set<TileID> = []
        for p in TilePicker.pick(v, detail: detail, tallest: 3000) where p.id.z - 2 >= TerrainMap.minZoom {
            out.insert(p.id.ancestor(min(p.id.z - 2, TerrainMap.maxZoom)))
        }
        let here = board.place(at: t)
        out.insert(TileID.containing(here.x, here.y, z: landZoom(c)))
        out.insert(TileID.containing(c.x, c.y, z: max(landZoom(c) - 2, TerrainMap.minZoom)))
        return out
    }

    /// The view, and how many times higher than in reality hills are drawn.
    private func camera(at t: Double) -> (CameraView, Double) {
        let c = board.camera(at: t)
        guard hilly(c) else { return (CameraView(c, width: width, height: height, round: s.globe), 0) }
        // Hills fade in as the camera comes down, or they'd pop up at once.
        let rise = clamp(s.terrainScale, 0.2, 5) * smooth(log2(Geo.world / 40 / c.width) + 0.02)
        // A blurred height, so the camera glides over bumps instead of following each one.
        let r = c.width * 0.18, z = max(landZoom(c) - 2, TerrainMap.minZoom)
        let around = land.heights([(c.x, c.y), (c.x + r, c.y), (c.x - r, c.y), (c.x, c.y + r), (c.x, c.y - r)], z: z)
        let ground = around.reduce(0, +) / 5 * rise
        var v = CameraView(c, width: width, height: height, round: s.globe, ground: ground)
        // Rise over hills between the camera and its target.
        var lift = 0.0
        for k in 1...8 {
            let f = Double(k) / 8, p = V3(0, 0, (ground + c.height) * v.up) * (1 - f) + v.eye * f
            let hill = land.height(c.x + p.x, c.y - p.y, z: z) * rise * v.up
            lift = max(lift, (hill + v.distance * 0.10 * f - p.z) / f)
        }
        if lift > 0 { v = CameraView(c, width: width, height: height, round: s.globe, ground: ground, lift: lift) }
        return (v, max(rise, 0.0001))
    }

    /// The map pictures `scene(at:)` will want, without working out the rest.
    func tilesNeeded(at t: Double) -> [TileID] {
        let (v, rise) = camera(at: t)
        return tiles(v, rise).map(\.pick.id)
    }

    func scene(at t: Double) -> FrameScene {
        let (v, rise) = camera(at: t)
        let hills = rise > 0
        let z = landZoom(v.state)
        let (metres, leg) = board.metres(at: t)
        let here = board.place(metres, leg: leg)
        let photo = s.mapStyle == .satellite || s.mapStyle == .hybrid
        let haze = SkyPainter.haze(s, v)
        var f = FrameScene(view: v, haze: haze)
        f.fog = TilePicker.fog(v)
        f.relief = hills ? (photo ? 0.45 : 0.85) : 0
        f.light = s.sky == .night && photo ? 0.62 : 1
        f.sky = SkyPainter.paint(s, v, haze, t) + SkyPainter.poles(s, v, f.light)
        f.tiles = tiles(v, rise)
        f.isRound = v.globe > 0
        if f.isRound {
            let m = v.ballMatrix, g = v.globe
            f.ball = (SIMD4<Float>(m.a * g), SIMD4<Float>(m.b * g), SIMD4<Float>(m.c * g), SIMD4<Float>(m.d * g))
            f.ballHeight = v.up * rise / v.radius
        }

        func ground(_ x: Double, _ y: Double) -> Double { hills ? land.height(x, y, z: z) * rise : 0 }
        let floor = ground(here.x, here.y)
        let relief = Relief(z: hills ? z : nil, rise: rise)
        fills(v, t, &f.line)
        borderLines(v, relief, &f.line)
        line(v, here, metres, relief, &f.line)

        let short = min(width, height)
        let kind = board.models[leg]
        var mark: (x: Double, y: Double, size: Double)?
        var direction = 0.0
        let size = v.state.width * 0.19 * clamp(s.markerSize, 0.1, 6) * (s.camera == .overview ? 0.8 : 1) * (1 - 0.4 * v.farOut)
        // The copy of the world that's nearest to the camera.
        let x = here.x + Geo.world * ((v.state.x - here.x) / Geo.world).rounded()
        if s.marker != .none, v.facing(x, here.y) {
            let stand = Stand(v, x, here.y, floor: floor, lift: here.lift, heading: board.heading(at: t))
            if let a = v.screen(stand.foot) {
                mark = (a.x, a.y, short * 0.19 * s.markerSize)
                if let b = v.screen(stand.foot + stand.ahead * size * 0.5) { direction = atan2(b.x - a.x, a.y - b.y) }
            }
            let grow = s.marker == .model ? board.modelScale(at: t) : smooth(t / 0.35)
            if s.marker == .model, grow > 0.02 {
                model(&f, v, kind, stand, size: size * kind.size * grow, t: t) { p in
                    // Only asked close to the ground, where the map is as good as flat.
                    ground(v.state.x + p.x, v.state.y - p.y) * v.up
                }
            } else if s.marker == .image, grow > 0.02 {
                sticker(&f, v, stand, size * 1.25 * grow, direction)
            }
        }
        f.overlay = OverlayLayout.build(board, v, t, here, metres, measure: measure, spot: { x, y, lift in
            let x = x + Geo.world * ((v.state.x - x) / Geo.world).rounded()
            guard v.facing(x, y) else { return nil }
            let p = v.local(x, y, metres: ground(x, y) + lift)
            if hills, self.hidden(p, v, z, rise) { return nil }
            return v.screen(p)
        }, traveller: mark, direction: direction, local: local)
        f.overlay = places.items(s, v, over: f.overlay, traveller: mark, ground: ground, measure: measure) + f.overlay
        return f
    }

    private func hidden(_ p: V3, _ v: CameraView, _ z: Int, _ rise: Double) -> Bool {
        var f = 0.04
        while f < 0.9 {
            let q = p + (v.eye - p) * f
            if land.height(v.state.x + q.x, v.state.y - q.y, z: z) * rise * v.up > q.z + v.distance * 0.015 { return true }
            f *= 1.45
        }
        return false
    }

    // MARK: Map and sky

    private func tiles(_ v: CameraView, _ rise: Double) -> [FrameScene.Tile] {
        TilePicker.pick(v, detail: detail, tallest: 5000 * rise).map { p in
            let size = p.id.size
            let west = p.id.minX + Double(p.copy) * Geo.world - v.state.x, north = v.state.y - p.id.minY
            let m = v.matrix, flat = 1 - v.globe
            return FrameScene.Tile(pick: p, matrix: (SIMD4<Float>(m.a * (size * flat)), SIMD4<Float>(m.b * (-size * flat)), SIMD4<Float>(m.c * (v.up * rise * flat)),
                                                     SIMD4<Float>((m * V4(west, north, 0, 1)) * flat)))
        }
    }

    // MARK: Countries

    private func fills(_ v: CameraView, _ t: Double, _ out: inout [ColorVertex]) {
        // Only from high up: from close by the outlines are too rough.
        let near = s.terrain ? Geo.world / 80 : Geo.world / 500, far = s.terrain ? Geo.world / 40 : Geo.world / 150
        let shown = smooth((v.state.width - near) / (far - near))
        guard s.fillCountries, shown > 0.01 else { return }
        for e in board.visits where t >= e.time && countries.countries.indices.contains(e.visit.country) {
            let c = countries.countries[e.visit.country], age = t - e.time
            let middle = (c.box.minX + c.box.maxX) / 2
            let shift = Geo.world * ((v.state.x - middle) / Geo.world).rounded()
            // Flares up on arrival, then settles.
            let alpha = Float(shown * (0.30 * smooth(age / 0.5) + 0.32 * smooth(age / 0.35) * (1 - smooth((age - 0.35) / 1.1))))
            let color = SIMD4<Float>(SIMD3<Float>(s.fillColor.vector) * alpha, alpha)
            let spots = c.points.indices.map { v.local(c.points[$0].x + shift, c.points[$0].y, direction: c.directions[$0]) }
            let facing = c.points.indices.map { v.facing(direction: c.directions[$0], at: spots[$0]) }
            guard facing.contains(true) else { continue }
            let placed = spots.map { p -> SIMD4<Float> in
                var q = v.clip(p)
                // In front of any ground. Flat triangles dip below a round Earth and its mountains, which made holes.
                q.z *= 0.01
                return SIMD4<Float>(q)
            }
            out.reserveCapacity(out.count + c.corners.count)
            for k in stride(from: 0, to: c.corners.count, by: 3) {
                let i = Int(c.corners[k]), j = Int(c.corners[k + 1]), l = Int(c.corners[k + 2])
                guard facing[i] || facing[j] || facing[l] else { continue }
                let a = placed[i], b = placed[j], d = placed[l]
                // Skips what's out of sight.
                if a.w <= 0 && b.w <= 0 && d.w <= 0 { continue }
                if a.x > a.w && b.x > b.w && d.x > d.w || a.x < -a.w && b.x < -b.w && d.x < -d.w { continue }
                if a.y > a.w && b.y > b.w && d.y > d.w || a.y < -a.w && b.y < -b.w && d.y < -d.w { continue }
                out.append(ColorVertex(position: a, color: color))
                out.append(ColorVertex(position: b, color: color))
                out.append(ColorVertex(position: d, color: color))
            }
        }
    }

    // MARK: Borders

    private func borderLines(_ v: CameraView, _ relief: Relief, _ out: inout [ColorVertex]) {
        guard s.borders != .none else { return }
        // Seen from space they'd be a thick scribble over the ball, so they come in as the camera comes down.
        let near = 1 - v.globe * smooth((v.state.width / v.radius - 0.55) / 0.75)
        guard near > 0.02 else { return }
        let u = min(width, height) / 1080 * mix(0.62, 1, near)
        // As far as the haze lets one see, or half the ball.
        let reach = v.globe > 0.99 ? Geo.world / 2 : min(v.distance * 9, Geo.world * 0.6)
        let color = SIMD3<Float>(s.borderColor.vector), horizon = v.horizon
        func draw(_ group: BorderLines.Group, _ wide: Double, _ alpha: Double) {
            guard alpha > 0.02 else { return }
            var beads: [Bead] = []
            let step = mix(3.2, 1.6, v.globe) / v.pixels(at: .zero)
            // Fine lines far off would only blur together.
            let reach = wide < 3 && v.globe < 0.99 ? min(reach, v.distance * 3.5) : reach
            for l in borders.lines(group, step: step) {
                for copy in [-1.0, 0, 1] {
                    let shift = (copy + (v.state.x / Geo.world).rounded(.down)) * Geo.world
                    guard l.box.minX + shift < v.state.x + reach, l.box.maxX + shift > v.state.x - reach,
                          l.box.minY < v.state.y + reach, l.box.maxY > v.state.y - reach else { continue }
                    // Too small to see from here.
                    if max(l.box.maxX - l.box.minX, l.box.maxY - l.box.minY) < step * 0.6 { continue }
                    var starts = true
                    for (i, p) in l.points.enumerated() {
                        // What's well behind the horizon, or too far off, is most of the world.
                        let hidden = v.globe > 0.99 ? dot(l.directions[i], horizon.toward) < horizon.least - 0.04 : abs(p.x + shift - v.state.x) > reach * 1.1 || abs(p.y - v.state.y) > reach * 1.1
                        if hidden { starts = true; continue }
                        beads.append(Bead(x: p.x + shift, y: p.y, lift: 0, color: color, starts: starts, direction: l.directions[i]))
                        starts = false
                    }
                    if v.globe > 0.99 { break }
                }
            }
            stroke(place(beads, v, 0, relief), v, wide * u, { $0 }, Float(alpha), &out)
        }
        if s.borders == .states { draw(.states, 2.4, 0.60 * smooth(log2(Geo.world / 12 / v.state.width) + 0.7) * near) }
        draw(.countries, 3.6, 0.88 * near)
    }

    // MARK: The line

    /// Which heights the lines follow, if any.
    private struct Relief {
        var z: Int?
        var rise: Double
    }

    private struct Bead {
        var x, y, lift: Double
        var color: SIMD3<Float>
        var starts = false
        /// Seen from the centre of the Earth, if that's been worked out already.
        var direction: V3?
    }

    private func line(_ v: CameraView, _ here: Storyboard.Place, _ metres: Double, _ z: Relief, _ out: inout [ColorVertex]) {
        guard s.lineWidth > 0.01 else { return }
        let all = board.vertices
        let split = Storyboard.upper(all.count) { all[$0].leg > here.leg || (all[$0].leg == here.leg && all[$0].distance > metres) }
        let color = split > 0 ? all[split - 1].color : all[0].color
        let now = Bead(x: here.x, y: here.y, lift: here.lift, color: color)
        // Copies of the world: a long trip can leave the one the camera is in.
        let shift = Geo.world * ((v.state.x - here.x) / Geo.world).rounded()

        func beads(_ range: Range<Int>, lead: Bead?, tail: Bead?) -> [Bead] {
            var out: [Bead] = []
            if var lead { lead.starts = true; out.append(lead) }
            var fresh = lead == nil
            // Only worked out again when there's another last point: a recording can have a hundred thousand of them.
            var step = 0.0, stepFor = -1
            for i in range {
                let a = all[i]
                if !s.joinGaps, board.route.legs[a.leg].isGap { fresh = true; continue }
                if !fresh, let last = out.last, i != range.upperBound - 1, a.lift == 0 {
                    // Points closer than a pixel or two to the last one can't be seen.
                    if stepFor != out.count { step = 1.6 / v.pixels(at: v.local(last.x + shift, last.y)); stepFor = out.count }
                    if abs(a.x - last.x) < step, abs(a.y - last.y) < step { continue }
                }
                out.append(Bead(x: a.x, y: a.y, lift: a.lift, color: a.color, starts: fresh))
                fresh = false
            }
            if let tail { out.append(tail) }
            return out
        }
        let u = min(width, height) / 1080, wide = 11 * u * s.lineWidth
        let done = beads(0..<split, lead: nil, tail: now)
        let edge = SIMD3<Float>(s.lineColor.luminance > 0.35 || s.lineColoring != .solid ? RGB(0x1A1D26).vector : RGB.white.vector)

        if s.showAhead {
            let rest = beads(split..<all.count, lead: now, tail: nil)
            let bright = s.dark || s.mapStyle == .satellite || s.mapStyle == .hybrid
            let grey = SIMD3<Float>(bright ? V3(0.90, 0.92, 0.95) : V3(0.45, 0.49, 0.56))
            stroke(place(rest, v, shift, z), v, wide * 0.55, { _ in grey }, 0.62, &out)
        }
        let placed = place(done, v, shift, z)
        if board.settings.flightArcs, done.contains(where: { $0.lift > 0 }) {
            // The shadow of the arc makes its height readable.
            stroke(place(done.map { var b = $0; b.lift = 0; return b }, v, shift, z), v, wide * 0.6, { _ in .zero }, 0.22, &out)
        }
        if s.lineOutline { stroke(placed, v, wide * 1.62, { _ in edge }, 1, &out) }
        stroke(placed, v, wide, { $0 }, 1, &out)
    }

    private struct Spot {
        var p: V3
        var color: SIMD3<Float>
        var starts: Bool
    }

    /// Beads laid onto the land, with extra ones where a long straight piece would cut through a hill.
    private func place(_ beads: [Bead], _ v: CameraView, _ shift: Double, _ relief: Relief) -> [Spot] {
        guard relief.z != nil || v.globe > 0 else {
            return beads.map { Spot(p: v.local($0.x + shift, $0.y, metres: $0.lift), color: $0.color, starts: $0.starts) }
        }
        var fine: [Bead] = []
        // On a ball, long pieces have to follow its curve.
        let step = min(relief.z == nil ? .infinity : v.state.width / 45, v.globe > 0 ? Geo.world / 150 : .infinity)
        for (i, b) in beads.enumerated() {
            if i > 0, !b.starts {
                let a = beads[i - 1]
                let n = min(Int(max(abs(b.x - a.x), abs(b.y - a.y)) / step), 60)
                let away = hypot((a.x + b.x) / 2 + shift - v.state.x, (a.y + b.y) / 2 - v.state.y)
                if n > 0, away < v.distance * 8 + hypot(b.x - a.x, b.y - a.y) {
                    for k in 1...n {
                        let f = Double(k) / Double(n + 1)
                        fine.append(Bead(x: mix(a.x, b.x, f), y: mix(a.y, b.y, f), lift: mix(a.lift, b.lift, f), color: a.color))
                    }
                }
            }
            fine.append(b)
        }
        let h = relief.z.map { z in land.heights(fine.map { ($0.x + shift, $0.y) }, z: z) }
        return fine.indices.map { i in
            let b = fine[i], metres = (h?[i] ?? 0) * relief.rise + b.lift
            let p = b.direction.map { v.local(b.x + shift, b.y, direction: $0, metres: metres) } ?? v.local(b.x + shift, b.y, metres: metres)
            return Spot(p: p, color: b.color, starts: b.starts)
        }
    }

    /// A band of steady width on screen along the spots, with round corners.
    private func stroke(_ spots: [Spot], _ v: CameraView, _ wide: Double, _ color: (SIMD3<Float>) -> SIMD3<Float>, _ alpha: Float,
                        _ out: inout [ColorVertex]) {
        let near = v.distance * 0.04
        // Moved a little towards the camera: same place on screen, but in front of the ground it lies on.
        // Less so on a ball, or lines from the far side would show around its edge.
        let pull = mix(0.02, 0.004, v.globe)
        func corner(_ x: Double, _ y: Double, _ z: Double, _ c: SIMD4<Float>) -> ColorVertex {
            ColorVertex(position: SIMD4(Float(x / width * 2 - 1), Float(1 - y / height * 2), Float(z), 1), color: c)
        }
        var lastDirection: SIMD2<Double>?
        for i in spots.indices.dropFirst() {
            if spots[i].starts { lastDirection = nil; continue }
            var a = spots[i - 1].p, b = spots[i].p
            let da = dot(a - v.eye, v.forward), db = dot(b - v.eye, v.forward)
            if da < near, db < near { lastDirection = nil; continue }
            if da < near { a = a + (b - a) * ((near - da) / (db - da)) } else if db < near { b = b + (a - b) * ((near - db) / (da - db)) }
            let ca = v.clip(a), cb = v.clip(b)
            if (ca.x < -ca.w && cb.x < -cb.w) || (ca.x > ca.w && cb.x > cb.w) || (ca.y < -ca.w && cb.y < -cb.w) || (ca.y > ca.w && cb.y > cb.w) {
                lastDirection = nil
                continue
            }
            let za = v.clip(a + (v.eye - a) * pull), zb = v.clip(b + (v.eye - b) * pull)
            let ax = (ca.x / ca.w + 1) / 2 * width, ay = (1 - ca.y / ca.w) / 2 * height
            let bx = (cb.x / cb.w + 1) / 2 * width, by = (1 - cb.y / cb.w) / 2 * height
            let long = hypot(bx - ax, by - ay)
            guard long > 0.05 else { continue }
            let dir = SIMD2((bx - ax) / long, (by - ay) / long)
            let ra = wide / 2 * clamp(v.distance / ca.w, 0.3, 1.6), rb = wide / 2 * clamp(v.distance / cb.w, 0.3, 1.6)
            let n = SIMD2(-dir.y, dir.x)
            let c = color(spots[i].color) * alpha, ink = SIMD4<Float>(c.x, c.y, c.z, alpha)
            let depthA = za.z / za.w, depthB = zb.z / zb.w
            let p0 = corner(ax + n.x * ra, ay + n.y * ra, depthA, ink), p1 = corner(ax - n.x * ra, ay - n.y * ra, depthA, ink)
            let p2 = corner(bx + n.x * rb, by + n.y * rb, depthB, ink), p3 = corner(bx - n.x * rb, by - n.y * rb, depthB, ink)
            out += [p0, p1, p2, p2, p1, p3]
            // See-through lines skip the corners: they'd show as darker spots.
            if alpha > 0.99, ra > 0.8, lastDirection.map({ ($0 * dir).sum() < 0.995 }) ?? true {
                let m = corner(ax, ay, depthA, ink)
                let sides = ra > 6 ? 12 : 8
                for k in 0..<sides {
                    let t0 = Double(k) / Double(sides) * 2 * .pi, t1 = Double(k + 1) / Double(sides) * 2 * .pi
                    out += [m, corner(ax + cos(t0) * ra, ay + sin(t0) * ra, depthA, ink), corner(ax + cos(t1) * ra, ay + sin(t1) * ra, depthA, ink)]
                }
            }
            lastDirection = dir
        }
    }

    // MARK: The model

    /// Where the traveller is, and which way is up and ahead there.
    private struct Stand {
        let foot: V3, floor: V3, ahead: V3, side: V3, up: V3
        let heading: Double

        init(_ v: CameraView, _ x: Double, _ y: Double, floor: Double, lift: Double, heading: Double) {
            let a = v.axes(x, y)
            foot = v.local(x, y, metres: floor + lift)
            self.floor = v.local(x, y, metres: floor)
            up = a.up
            ahead = a.east * sin(heading) + a.north * cos(heading)
            side = a.east * cos(heading) - a.north * sin(heading)
            self.heading = heading
        }
    }

    /// An image flat on the ground, or upright and facing the camera.
    private func sticker(_ f: inout FrameScene, _ v: CameraView, _ stand: Stand, _ size: Double, _ direction: Double) {
        let aspect = clamp(s.imageAspect, 0.05, 20)
        let w = size * min(1, aspect), h = size * min(1, 1 / aspect)
        let across: V3, along: V3, centre: V3
        if s.imageLies {
            let turned = s.markerTurns
            // Without turning, its top points the way the camera looks.
            let look = unit(v.forward - stand.up * dot(v.forward, stand.up) + v.above * 1e-3)
            along = turned ? stand.ahead : look
            across = turned ? stand.side : unit(cross(look, stand.up))
            centre = stand.foot + stand.up * size * 0.02
        } else {
            let turn = s.markerTurns ? direction : 0
            across = v.right * cos(turn) - v.above * sin(turn)
            along = v.right * sin(turn) + v.above * cos(turn)
            centre = stand.foot + (s.markerTurns ? .zero : v.above * h * 0.5)
        }
        f.sticker = .init(corners: [(-0.5, 0.5), (0.5, 0.5), (-0.5, -0.5), (0.5, -0.5)].map { a, b in
            var c = v.clip(centre + across * (a * w) + along * (b * h))
            c.z *= 0.02
            return SIMD4<Float>(c)
        })
    }

    private func model(_ f: inout FrameScene, _ v: CameraView, _ kind: ModelKind, _ stand: Stand, size: Double, t: Double, ground: (V3) -> Double) {
        let foot = stand.foot, ahead = stand.ahead, up = stand.up
        var pitch = 0.0
        if length(of: foot - stand.floor) > size * 0.02 || kind.flies || v.globe > 0.5 {
            let a = board.place(at: max(t - 0.05, 0)), b = board.place(at: t + 0.05)
            let run = hypot(b.x - a.x, b.y - a.y)
            if run > 0 { pitch = clamp(atan2((b.lift - a.lift) * v.up, run), -0.6, 0.6) }
        } else {
            // On a slope the wheels stay on the ground.
            pitch = clamp(atan2(ground(foot + ahead * size * 0.45) - ground(foot - ahead * size * 0.45), size * 0.9), -0.7, 0.7)
        }
        if kind == .balloon { pitch = 0 }
        let bob = kind.flies ? sin(t * 2.2) * 0.015 : kind.floats ? sin(t * 1.9) * 0.012 : 0
        let base = foot + up * ((kind.hover + bob) * size)
        let axes = M4(a: V4(stand.side, 0), b: V4(ahead, 0), c: V4(up, 0), d: V4(base, 1))
        let place = axes * .turnX(pitch) * .turnY(board.lean(at: t) * kind.leans) * .scale(size)

        // A soft shadow on the ground, fainter the higher it flies.
        let height = dot(base - stand.floor, up)
        let dark = 0.42 * clamp(1 - height / (size * 6), 0.25, 1)
        let side = stand.side, spread = 1 + clamp(height / size, 0, 1) * 0.3
        let centre = stand.floor + up * size * 0.01
        let (half, long) = kind.footprint
        let n = 24
        func shadow(_ k: Int, _ r: Double, _ alpha: Double) -> ColorVertex {
            let a = Double(k) / Double(n) * 2 * .pi
            let p = centre + side * (cos(a) * half * r * spread * size) + ahead * (sin(a) * long * r * spread * size)
            let q = v.clip(p + (v.eye - p) * mix(0.025, 0.006, v.globe))
            return ColorVertex(position: SIMD4<Float>(q), color: SIMD4(0, 0, 0, Float(alpha)))
        }
        for k in 0..<n {
            f.line += [shadow(k, 0, dark), shadow(k, 0.7, dark), shadow(k + 1, 0.7, dark)]
            f.line += [shadow(k, 0.7, dark), shadow(k, 1.25, 0), shadow(k + 1, 0.7, dark), shadow(k + 1, 0.7, dark), shadow(k, 1.25, 0), shadow(k + 1, 1.25, 0)]
        }

        // Lit from above the camera's left shoulder, so no side is ever lost in the dark.
        let look = V3(sin(v.state.heading), cos(v.state.heading), 0)
        let light = unit(V3(0, 0, 1) - v.right * 0.55 - look * 0.65)
        let mesh = kind.mesh(color: s.markerColor.vector, turn: board.phase(at: t))
        f.model.reserveCapacity(mesh.faces.count * 3)
        func turned(_ n: V3) -> V3 {
            let r = place * V4(n.x, n.y, n.z, 0)
            return unit(V3(r.x, r.y, r.z))
        }
        for face in mesh.faces {
            let a = place.point(face.p0), b = place.point(face.p1), c = place.point(face.p2)
            let normal = unit(cross(b - a, c - a))
            guard dot(normal, v.eye - a) > 0 else { continue }
            func ink(_ n: V3) -> SIMD4<Float> {
                let lit = 0.52 + 0.60 * max(0, dot(n, light))
                let shown = face.color * mix(lit, 1.05, face.glow)
                return SIMD4<Float>(Float(min(shown.x, 1)), Float(min(shown.y, 1)), Float(min(shown.z, 1)), 1)
            }
            let inks: [SIMD4<Float>]
            if let n = face.normals { inks = [ink(turned(n.0)), ink(turned(n.1)), ink(turned(n.2))] } else { let i = ink(normal); inks = [i, i, i] }
            for (p, ink) in zip([a, b, c], inks) {
                var q = v.clip(p)
                // Squeezed into the very front of the depth range, in front of any map.
                q.z *= 0.02
                f.model.append(ColorVertex(position: SIMD4<Float>(q), color: ink))
            }
        }
    }
}

extension ModelKind {
    /// Half the width and length of its shadow, in model lengths.
    var footprint: (Double, Double) {
        switch self {
        case .plane: (0.28, 0.42)
        case .walker, .backpacker, .trekker, .hitchhiker, .runner: (0.13, 0.15)
        case .balloon: (0.2, 0.2)
        case .bike, .mountainBike, .motorbike: (0.09, 0.46)
        case .bus, .train, .ship, .kayak, .lorry, .cargoShip: (0.17, 0.5)
        case .cargoTrain: (0.13, 0.5)
        case .rocket: (0.12, 0.45)
        case .arrow: (0.3, 0.4)
        default: (0.24, 0.5)
        }
    }
}
