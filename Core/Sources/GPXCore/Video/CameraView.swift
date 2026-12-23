import Foundation

/// Where the camera is and what it looks at. `x` and `y` are map points, `height` metres above the ground.
struct CameraState: Equatable, Sendable {
    var x, y: Double
    var height = 0.0
    /// Map points across the shorter side of the picture, at the target.
    var width: Double
    /// Radians clockwise from north, and from straight down.
    var heading = 0.0
    var tilt = 0.0
    /// How far below the middle the target sits, as a fraction of half the picture's height.
    var drop = 0.0

    /// Part of the way to `o`. Zooming and moving are tied together, so the target never rushes off screen.
    func toward(_ o: CameraState, _ f: Double) -> CameraState {
        if f <= 0 { return self }
        if f >= 1 { return o }
        let w = exp(mix(log(width), log(o.width), f))
        let part = abs(log(width / o.width)) < 0.05 ? f : (w - width) / (o.width - width)
        return CameraState(x: mix(x, o.x, part), y: mix(y, o.y, part), height: mix(height, o.height, f), width: w,
                           heading: mix(heading, o.heading, f), tilt: mix(tilt, o.tilt, f), drop: mix(drop, o.drop, f))
    }
}

/// The camera worked out for a picture size: turns places into pixels. Lengths are map points, with the target's
/// position on the map as the origin, x east, y north and z up.
struct CameraView: Sendable {
    static let fieldOfView = 34.0 * Double.pi / 180

    let state: CameraState
    let width: Double
    let height: Double
    /// Map points per metre of height, exaggeration included.
    let up: Double
    let distance: Double
    let eye: V3
    let forward: V3
    let right: V3
    let above: V3
    /// Pixels per unit of slope.
    let focal: Double
    let matrix: M4
    /// How round the Earth is drawn: 0 is a flat map, 1 a ball.
    let globe: Double
    /// The ball's radius in map points, and which way east, north and up are at the target, seen from its centre.
    let radius: Double
    private let east: V3, north: V3, zenith: V3

    /// Round when some four hundred kilometres are in view, flat below sixty, and something in between on the way.
    static func roundness(_ width: Double) -> Double { smooth((log2(width / Geo.world) + 9.4) / 2.7) }

    /// 1 when the whole ball is in view: things on it are drawn smaller then.
    var farOut: Double { globe * smooth((state.width / radius - 0.7) / 1.1) }

    /// Which way a place lies from the centre of the Earth.
    static func direction(_ x: Double, _ y: Double) -> V3 {
        let lon = x / Geo.world * 2 * .pi - .pi, n = .pi * (1 - 2 * y / Geo.world)
        let c = 1 / cosh(n)
        return V3(c * cos(lon), c * sin(lon), tanh(n))
    }

    static func mapPlace(_ d: V3) -> (x: Double, y: Double) {
        Geo.project(asin(clamp(d.z, -1, 1)) * 180 / .pi, atan2(d.y, d.x) * 180 / .pi)
    }

    /// `ground` is the terrain at the target in metres; `lift` raises the camera over hills in its way.
    init(_ s: CameraState, width: Double, height: Double, round: Bool, ground: Double = 0, lift: Double = 0) {
        state = s
        self.width = width
        self.height = height
        let lat = Geo.unproject(s.x, s.y).lat
        up = Geo.mapPointsPerMetre(lat)
        radius = 6_371_008.8 * up
        globe = round ? Self.roundness(s.width) : 0
        let zenith = Self.direction(s.x, s.y)
        let east = unit(cross(V3(0, 0, 1), zenith))
        self.zenith = zenith
        self.east = east
        north = cross(zenith, east)
        let short = min(width, height)
        focal = short / 2 / tan(Self.fieldOfView / 2)
        distance = s.width / 2 / tan(Self.fieldOfView / 2)
        let target = V3(0, 0, (ground + s.height) * up)
        let ahead = V3(sin(s.heading), cos(s.heading), 0)
        let eye = target - ahead * (distance * sin(s.tilt)) + V3(0, 0, distance * cos(s.tilt) + lift)
        self.eye = eye
        let right = V3(cos(s.heading), -sin(s.heading), 0), forward = unit(target - eye), above = cross(right, forward)
        self.right = right
        self.forward = forward
        self.above = above
        let near = distance * 0.03, far = distance * 60
        let sx = focal / (width / 2), sy = focal / (height / 2)
        let k = far / (far - near)
        // Rows of the projection applied to (right, above, forward), written out as columns.
        func column(_ i: Int) -> V4 {
            V4(right[i] * sx, above[i] * sy - forward[i] * s.drop, forward[i] * k, forward[i])
        }
        let e = V3(dot(right, eye), dot(above, eye), dot(forward, eye))
        matrix = M4(a: column(0), b: column(1), c: column(2),
                    d: V4(-e.x * sx, -e.y * sy + e.z * s.drop, (-e.z - near) * k, -e.z))
    }

    func local(_ x: Double, _ y: Double, metres: Double = 0) -> V3 {
        let flat = V3(x - state.x, state.y - y, metres * up)
        guard globe > 0 else { return flat }
        let ball = ballPlace(Self.direction(x, y), metres: metres)
        return globe < 1 ? flat + (ball - flat) * globe : ball
    }

    func ballPlace(_ d: V3, metres: Double = 0) -> V3 {
        V3(dot(d, east), dot(d, north), dot(d, zenith)) * (radius + metres * up) - V3(0, 0, radius)
    }

    /// The same for a place whose `direction` is known.
    func local(_ x: Double, _ y: Double, direction d: V3, metres: Double = 0) -> V3 {
        let flat = V3(x - state.x, state.y - y, metres * up)
        guard globe > 0 else { return flat }
        return globe < 1 ? flat + (ballPlace(d, metres: metres) - flat) * globe : ballPlace(d, metres: metres)
    }

    /// East, north and straight up at a place.
    func axes(_ x: Double, _ y: Double) -> (east: V3, north: V3, up: V3) {
        globe > 0 ? axes(Self.direction(x, y)) : (V3(1, 0, 0), V3(0, 1, 0), V3(0, 0, 1))
    }

    /// Which way the surface goes, worked out rather than tried: this is asked for every point of every border.
    private func axes(_ d: V3) -> (east: V3, north: V3, up: V3) {
        let c = max((d.x * d.x + d.y * d.y).squareRoot(), 1e-12), k = radius * 2 * .pi / Geo.world * globe, flat = 1 - globe
        func turned(_ v: V3) -> V3 { V3(dot(v, east), dot(v, north), dot(v, zenith)) * k }
        let a = unit(V3(flat, 0, 0) + turned(V3(-d.y, d.x, 0))), b = unit(V3(0, flat, 0) + turned(V3(-d.z * d.x, -d.z * d.y, c * c)))
        return (a, b, unit(cross(a, b)))
    }

    /// False on the far side of the Earth.
    func facing(_ x: Double, _ y: Double) -> Bool {
        globe == 0 || dot(axes(x, y).up, eye - local(x, y)) > 0
    }

    func facing(direction d: V3, at p: V3) -> Bool { globe == 0 || dot(axes(d).up, eye - p) > 0 }

    /// Which way the eye is from the centre of the Earth, and how much of that a direction must have to be before the horizon.
    var horizon: (toward: V3, least: Double) {
        let e = eye + V3(0, 0, radius), far = max(length(of: e), radius)
        return ((east * e.x + north * e.y + zenith * e.z) * (1 / far), radius / far)
    }

    /// Turns directions from the centre of the Earth into clip space, column by column.
    var ballMatrix: M4 {
        func column(_ i: Int) -> V4 { matrix * V4(east[i] * radius, north[i] * radius, zenith[i] * radius, 0) }
        return M4(a: column(0), b: column(1), c: column(2), d: matrix * V4(0, 0, -radius, 1))
    }

    func clip(_ p: V3) -> V4 { matrix * V4(p.x, p.y, p.z, 1) }

    /// Pixels from the top left, and the distance along the view. Nil behind the camera.
    func screen(_ p: V3) -> (x: Double, y: Double, depth: Double)? {
        let c = clip(p)
        guard c.w > distance * 0.03 else { return nil }
        return ((c.x / c.w + 1) / 2 * width, (1 - c.y / c.w) / 2 * height, c.w)
    }

    /// Pixels covered by one map point at `p`.
    func pixels(at p: V3) -> Double { focal / max(dot(p - eye, forward), distance * 0.03) }

    /// The place on the map (as map points) under a pixel, unless it shows the sky.
    func ground(_ px: Double, _ py: Double) -> (x: Double, y: Double)? {
        let nx = px / width * 2 - 1, ny = 1 - py / height * 2
        let ray = forward + right * (nx * width / 2 / focal) + above * ((ny + state.drop) * height / 2 / focal)
        if globe > 0.5 {
            let from = eye + V3(0, 0, radius), r = unit(ray)
            let b = dot(from, r), c = dot(from, from) - radius * radius
            guard b * b > c else { return nil }
            let p = unit(from + r * (-b - (b * b - c).squareRoot()))
            var place = Self.mapPlace(east * p.x + north * p.y + zenith * p.z)
            place.x += Geo.world * ((state.x - place.x) / Geo.world).rounded()
            return place
        }
        guard ray.z < -1e-6 else { return nil }
        let p = eye + ray * (-eye.z / ray.z)
        return (state.x + p.x, state.y - p.y)
    }

    /// Looks at all of `points` (map points), leaving room at the edges.
    static func showing(_ points: [(x: Double, y: Double)], heading: Double, tilt: Double, width: Double, height: Double, round: Bool,
                        room: (side: Double, top: Double, bottom: Double)) -> CameraState {
        var box = Box.empty
        for p in points { box.add(p.x, p.y) }
        let least = 300 * Geo.mapPointsPerMetre(Geo.unproject(box.minX, (box.minY + box.maxY) / 2).lat)
        let span = max(box.maxX - box.minX, box.maxY - box.minY, least)
        var s = CameraState(x: (box.minX + box.maxX) / 2, y: (box.minY + box.maxY) / 2, width: span * 1.5, heading: heading, tilt: tilt)
        if round, span > Geo.world / 5 {
            // Start from the middle of the points on the ball rather than on the flat map.
            let middle = points.reduce(V3.zero) { $0 + direction($1.x, $1.y) } / Double(points.count)
            if length(of: middle) > 0.12 {
                let c = mapPlace(unit(middle))
                s.x = c.x + Geo.world * ((s.x - c.x) / Geo.world).rounded()
                s.y = c.y
            }
        }
        for _ in 0..<12 {
            let v = CameraView(s, width: width, height: height, round: round)
            var lo = (x: Double.infinity, y: Double.infinity), hi = (x: -Double.infinity, y: -Double.infinity)
            for p in points {
                guard v.facing(p.x, p.y) else { continue }
                let q = v.local(p.x, p.y)
                let c = v.clip(q)
                guard c.w > v.distance * 0.1 else { hi.y = 4; lo.y = -4; continue }
                lo = (min(lo.x, c.x / c.w), min(lo.y, c.y / c.w))
                hi = (max(hi.x, c.x / c.w), max(hi.y, c.y / c.w))
            }
            guard lo.x <= hi.x else { break }
            let roomX = 2 - 2 * room.side, roomY = 2 - room.top - room.bottom
            let need = max((hi.x - lo.x) / roomX, (hi.y - lo.y) / roomY)
            // Centre what's shown inside the space that's left.
            let cx = (lo.x + hi.x) / 2, cy = (lo.y + hi.y) / 2 - (room.bottom - room.top) / 2
            if let g = v.ground((cx + 1) / 2 * width, (1 - cy) / 2 * height), need < 4 {
                s.x = g.x
                s.y = clamp(g.y, Geo.world * 0.12, Geo.world * 0.88)
            }
            s.width = max(s.width * clamp(need, 0.3, 3), least)
            // The whole ball is as much as there is to see.
            if round { s.width = min(s.width, v.radius * 2.75) }
        }
        return s
    }
}
