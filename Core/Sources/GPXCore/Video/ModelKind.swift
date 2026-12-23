import Foundation

enum ModelKind: String, Codable, CaseIterable, Sendable {
    case walker, backpacker, trekker, hitchhiker, runner, skier, bike, mountainBike, motorbike
    case car, offRoader, peopleCarrier, van, bus, lorry, train, cargoTrain
    case plane, helicopter, balloon, rocket, sailboat, speedboat, ship, cargoShip, kayak, arrow

    var title: String {
        switch self {
        case .walker: "Walker"
        case .backpacker: "Backpacker"
        case .trekker: "Trekker"
        case .hitchhiker: "Hitchhiker"
        case .runner: "Runner"
        case .skier: "Skier"
        case .bike: "Bike"
        case .mountainBike: "Mountain Bike"
        case .motorbike: "Motorbike"
        case .car: "Car"
        case .offRoader: "4×4"
        case .peopleCarrier: "People Carrier"
        case .van: "Camper Van"
        case .bus: "Bus"
        case .lorry: "Lorry"
        case .train: "Train"
        case .cargoTrain: "Freight Train"
        case .plane: "Plane"
        case .helicopter: "Helicopter"
        case .balloon: "Balloon"
        case .rocket: "Rocket"
        case .sailboat: "Sailing Boat"
        case .speedboat: "Speedboat"
        case .ship: "Ship"
        case .cargoShip: "Cargo Ship"
        case .kayak: "Kayak"
        case .arrow: "Arrow"
        }
    }

    /// Flies in an arc and takes the shortest way round the globe.
    var flies: Bool { self == .plane || self == .helicopter || self == .balloon || self == .rocket }

    var floats: Bool { self == .sailboat || self == .speedboat || self == .ship || self == .cargoShip || self == .kayak }

    var isOnFoot: Bool { self == .walker || self == .backpacker || self == .trekker || self == .hitchhiker || self == .runner }

    /// How high it hovers over the line, in model lengths.
    var hover: Double {
        switch self {
        case .helicopter: 0.35
        case .balloon: 0.25
        case .plane, .rocket: 0.12
        default: 0
        }
    }

    /// Leans into turns.
    var leans: Double {
        switch self {
        case .plane: 1
        case .motorbike, .bike, .mountainBike: 0.6
        case .helicopter, .kayak, .skier, .speedboat: 0.4
        default: 0
        }
    }

    /// Relative to the others at the same size setting: a walker drawn as long as a bus would tower over it.
    var size: Double {
        switch self {
        case .cargoShip, .cargoTrain: 1.4
        case .plane, .ship, .train, .lorry: 1.25
        case .bus, .rocket: 1.1
        case .walker, .backpacker, .trekker, .hitchhiker, .runner, .arrow: 0.85
        default: 1
        }
    }
}

/// Triangles in model space: y is forward, x right, z up, the ground at 0 and the longest side about 1.
struct Mesh: Sendable {
    struct Face: Sendable {
        var p0, p1, p2: V3
        var color: V3
        /// Glass and lamps keep more of their own colour in the shade.
        var glow = 0.0
        /// Directions out of a rounded surface at each corner, which make it look smooth. Nil for flat sides.
        var normals: (V3, V3, V3)?
    }
    private(set) var faces: [Face] = []
    private var stack: [M4] = [.identity]

    mutating func with(_ m: M4, _ body: (inout Mesh) -> Void) {
        stack.append(stack.last! * m)
        body(&self)
        stack.removeLast()
    }

    mutating func tri(_ a: V3, _ b: V3, _ c: V3, _ color: V3, glow: Double = 0, normals: (V3, V3, V3)? = nil) {
        let m = stack.last!
        func turned(_ n: V3) -> V3 {
            let r = m * V4(n.x, n.y, n.z, 0)
            return unit(V3(r.x, r.y, r.z))
        }
        faces.append(Face(p0: m.point(a), p1: m.point(b), p2: m.point(c), color: color, glow: glow,
                          normals: normals.map { (turned($0.0), turned($0.1), turned($0.2)) }))
    }

    /// A smooth skin over rings of points, each going round anticlockwise seen from the end of the row of rings.
    mutating func skin(_ rings: [[V3]], _ color: (Int, Int) -> V3, glow: Double = 0) {
        let n = rings[0].count, last = rings.count - 1
        func normal(_ i: Int, _ k: Int) -> V3 {
            let around = rings[i][(k + 1) % n] - rings[i][(k + n - 1) % n], along = rings[min(i + 1, last)][k] - rings[max(i - 1, 0)][k]
            let v = cross(around, along)
            return length(of: v) > 1e-12 ? unit(v) : unit(along)
        }
        for i in 0..<last {
            for k in 0..<n {
                let j = (k + 1) % n
                let a = rings[i][k], b = rings[i][j], c = rings[i + 1][j], d = rings[i + 1][k]
                let na = normal(i, k), nb = normal(i, j), nc = normal(i + 1, j), nd = normal(i + 1, k)
                tri(a, b, c, color(i, k), glow: glow, normals: (na, nb, nc))
                tri(a, c, d, color(i, k), glow: glow, normals: (na, nc, nd))
            }
        }
    }

    /// A rod with round ends.
    mutating func limb(_ a: V3, _ b: V3, _ r0: Double, _ r1: Double, _ color: V3, sides: Int = 12) {
        bar(a, b, r0, r1, color, sides: sides)
        ball(a, V3(r0, r0, r0), color, rings: 6, sides: sides)
        ball(b, V3(r1, r1, r1), color, rings: 6, sides: sides)
    }

    /// A rounded body standing up, through oval slices from bottom to top.
    mutating func body(_ slices: [(z: Double, y: Double, w: Double, d: Double)], _ color: V3, sides: Int = 16) {
        skin(slices.map { s in
            (0..<sides).map { k in
                let t = Double(k) / Double(sides) * 2 * .pi
                return V3(cos(t) * s.w, s.y + sin(t) * s.d, s.z)
            }
        }, { _, _ in color })
    }

    /// Corners anticlockwise seen from outside.
    mutating func quad(_ a: V3, _ b: V3, _ c: V3, _ d: V3, _ color: V3, glow: Double = 0) {
        tri(a, b, c, color, glow: glow)
        tri(a, c, d, color, glow: glow)
    }

    /// A box around `c`; `top` shrinks and shifts the upper face, for cabins and bonnets.
    mutating func box(_ c: V3, _ size: V3, _ color: V3, top: (x: Double, y: Double, shift: Double) = (1, 1, 0), glow: Double = 0) {
        let h = size / 2
        func p(_ x: Double, _ y: Double, _ z: Double) -> V3 {
            z > 0 ? c + V3(x * h.x * top.x, y * h.y * top.y + top.shift, h.z) : c + V3(x * h.x, y * h.y, -h.z)
        }
        quad(p(-1, -1, 1), p(1, -1, 1), p(1, 1, 1), p(-1, 1, 1), color, glow: glow)
        quad(p(-1, 1, -1), p(1, 1, -1), p(1, -1, -1), p(-1, -1, -1), color, glow: glow)
        quad(p(1, -1, -1), p(1, 1, -1), p(1, 1, 1), p(1, -1, 1), color, glow: glow)
        quad(p(-1, 1, -1), p(-1, -1, -1), p(-1, -1, 1), p(-1, 1, 1), color, glow: glow)
        quad(p(1, 1, -1), p(-1, 1, -1), p(-1, 1, 1), p(1, 1, 1), color, glow: glow)
        quad(p(-1, -1, -1), p(1, -1, -1), p(1, -1, 1), p(-1, -1, 1), color, glow: glow)
    }

    /// A round bar from `a` to `b`.
    mutating func bar(_ a: V3, _ b: V3, _ r0: Double, _ r1: Double? = nil, _ color: V3, sides: Int = 10, glow: Double = 0) {
        let r1 = r1 ?? r0
        let axis = unit(b - a)
        let side = unit(cross(axis, abs(axis.z) < 0.9 ? V3(0, 0, 1) : V3(1, 0, 0)))
        let up = cross(axis, side)
        func ring(_ k: Int) -> V3 {
            let t = Double(k) / Double(sides) * 2 * .pi
            return side * cos(t) + up * sin(t)
        }
        for k in 0..<sides {
            let n0 = ring(k), n1 = ring(k + 1)
            tri(a + n0 * r0, a + n1 * r0, b + n1 * r1, color, glow: glow, normals: (n0, n1, n1))
            tri(a + n0 * r0, b + n1 * r1, b + n0 * r1, color, glow: glow, normals: (n0, n1, n0))
            if r0 > 0 { tri(a, a + n1 * r0, a + n0 * r0, color, glow: glow) }
            if r1 > 0 { tri(b, b + n0 * r1, b + n1 * r1, color, glow: glow) }
        }
    }

    mutating func ball(_ c: V3, _ r: V3, _ color: V3, rings: Int = 8, sides: Int = 14, stripes: V3? = nil, glow: Double = 0) {
        func p(_ i: Int, _ k: Int) -> V3 {
            let v = Double(i) / Double(rings) * .pi, u = Double(k) / Double(sides) * 2 * .pi
            return c + V3(sin(v) * cos(u), sin(v) * sin(u), -cos(v)) * r
        }
        func n(_ i: Int, _ k: Int) -> V3 { unit((p(i, k) - c) / (r * r)) }
        for i in 0..<rings {
            for k in 0..<sides {
                let color = k % 2 == 1 ? stripes ?? color : color
                if i > 0 { tri(p(i, k), p(i, k + 1), p(i + 1, k + 1), color, glow: glow, normals: (n(i, k), n(i, k + 1), n(i + 1, k + 1))) }
                if i < rings - 1 { tri(p(i, k), p(i + 1, k + 1), p(i + 1, k), color, glow: glow, normals: (n(i, k), n(i + 1, k + 1), n(i + 1, k))) }
            }
        }
    }

    /// A rounded body through oval slices along y: a fuselage or a hull.
    mutating func hull(_ slices: [(y: Double, z: Double, w: Double, h: Double)], _ color: V3, sides: Int = 16, belly: V3? = nil) {
        func p(_ s: (y: Double, z: Double, w: Double, h: Double), _ k: Int) -> V3 {
            let t = (Double(k) + 0.5) / Double(sides) * 2 * .pi
            return V3(cos(t) * s.w, s.y, s.z + sin(t) * s.h)
        }
        // Seen from the front, going round the other way.
        skin(slices.map { s in (0..<sides).map { p(s, sides - 1 - $0) } }, { _, k in
            sin((Double(sides - 1 - k)) / Double(sides) * 2 * .pi) < -0.3 ? belly ?? color : color
        })
        if let s = slices.first { for k in 1..<sides - 1 { tri(p(s, 0), p(s, k), p(s, k + 1), color) } }
        if let e = slices.last { for k in 1..<sides - 1 { tri(p(e, 0), p(e, k + 1), p(e, k), color) } }
    }

    /// A flat shape given a thickness along `depth`: wings, fins, sails.
    mutating func plate(_ outline: [V3], _ depth: V3, _ color: V3) {
        let a = outline.map { $0 - depth / 2 }, b = outline.map { $0 + depth / 2 }
        let n = outline.count
        // Which way round the outline goes decides which side is out.
        var normal = V3.zero
        for i in 1..<n - 1 { normal += cross(outline[i] - outline[0], outline[i + 1] - outline[0]) }
        let flip = dot(normal, depth) < 0
        for i in 1..<n - 1 {
            if flip { tri(b[0], b[i + 1], b[i], color); tri(a[0], a[i], a[i + 1], color) }
            else { tri(b[0], b[i], b[i + 1], color); tri(a[0], a[i + 1], a[i], color) }
        }
        for i in 0..<n {
            let j = (i + 1) % n
            if flip { quad(a[j], a[i], b[i], b[j], color) } else { quad(a[i], a[j], b[j], b[i], color) }
        }
    }

    mutating func wheel(_ c: V3, _ r: Double, _ width: Double, turn: Double, tyre: V3 = V3(0.10, 0.10, 0.12)) {
        let rim = V3(0.72, 0.74, 0.78)
        let half = V3(width / 2, 0, 0)
        with(.move(c.x, c.y, c.z) * .turnX(-turn)) { m in
            m.bar(-half, half, r, nil, tyre, sides: 20)
            m.bar(-half * 1.12, half * 1.12, r * 0.60, nil, rim, sides: 16)
            m.bar(-half * 1.2, half * 1.2, r * 0.20, nil, tyre, sides: 5)
        }
    }
}

extension ModelKind {
    /// The model in the given colour. `turn` drives whatever moves (wheels, legs, propellers), in radians.
    func mesh(color: V3, turn: Double) -> Mesh {
        var m = Mesh()
        let dark = V3(0.13, 0.14, 0.17), glass = V3(0.30, 0.46, 0.58), white = V3(0.95, 0.95, 0.94), grey = V3(0.62, 0.64, 0.68)
        let lamp = V3(1.0, 0.93, 0.65), red = V3(0.80, 0.10, 0.08), wood = V3(0.55, 0.36, 0.20)
        let shade = color * 0.72

        switch self {
        case .car:
            m.box(V3(0, 0, 0.15), V3(0.44, 0.98, 0.14), color, top: (0.96, 0.98, 0))
            m.box(V3(0, -0.06, 0.285), V3(0.40, 0.58, 0.15), glass, top: (0.80, 0.62, -0.02), glow: 0.25)
            m.box(V3(0, -0.08, 0.37), V3(0.325, 0.36, 0.025), color)
            for x in [-0.15, 0.15] {
                m.box(V3(x, 0.485, 0.17), V3(0.09, 0.03, 0.045), lamp, glow: 0.8)
                m.box(V3(x, -0.485, 0.17), V3(0.10, 0.03, 0.04), red, glow: 0.6)
            }
            m.box(V3(0, 0, 0.09), V3(0.45, 1.0, 0.04), dark)
            for x in [-0.205, 0.205] { for y in [-0.30, 0.31] { m.wheel(V3(x, y, 0.095), 0.095, 0.07, turn: turn) } }

        case .offRoader:
            m.box(V3(0, 0, 0.225), V3(0.45, 0.94, 0.15), color, top: (0.98, 0.99, 0))
            m.box(V3(0, -0.12, 0.365), V3(0.43, 0.66, 0.14), glass, top: (0.90, 0.93, -0.01), glow: 0.25)
            m.box(V3(0, -0.13, 0.445), V3(0.40, 0.62, 0.03), white)
            for x in [-0.202, 0.202] { for y in [-0.42, -0.20, 0.02, 0.185] { m.box(V3(x, y, 0.365), V3(0.03, 0.035, 0.14), color) } }
            // Arches, bumpers, and a grille with round lamps.
            for x in [-0.215, 0.215] { for y in [-0.29, 0.29] { m.box(V3(x, y, 0.215), V3(0.07, 0.29, 0.07), dark, top: (1, 0.7, 0)) } }
            m.box(V3(0, 0.485, 0.165), V3(0.44, 0.06, 0.06), dark)
            m.box(V3(0, -0.485, 0.165), V3(0.44, 0.05, 0.06), dark)
            m.box(V3(0, 0.472, 0.245), V3(0.18, 0.015, 0.07), dark)
            for x in [-0.155, 0.155] {
                m.bar(V3(x, 0.465, 0.245), V3(x, 0.482, 0.245), 0.036, nil, lamp, sides: 14, glow: 0.8)
                m.box(V3(x * 1.2, -0.472, 0.25), V3(0.04, 0.02, 0.06), red, glow: 0.6)
            }
            // The spare wheel, a roof rack with luggage, and a snorkel.
            m.with(.move(0, -0.515, 0.30) * .turnZ(.pi / 2)) { $0.wheel(.zero, 0.115, 0.07, turn: 0) }
            for x in [-0.17, 0.17] { m.bar(V3(x, -0.42, 0.485), V3(x, 0.15, 0.485), 0.010, nil, dark, sides: 6) }
            for y in [-0.42, -0.23, -0.04, 0.15] { m.bar(V3(-0.17, y, 0.485), V3(0.17, y, 0.485), 0.009, nil, dark, sides: 6) }
            m.pillow(V3(0, -0.29, 0.525), V3(0.13, 0.10, 0.045), wood, soft: 0.4)
            m.box(V3(-0.07, -0.02, 0.525), V3(0.11, 0.15, 0.065), V3(0.34, 0.40, 0.30))
            m.box(V3(0.08, -0.02, 0.52), V3(0.10, 0.16, 0.055), V3(0.90, 0.70, 0.20))
            m.bar(V3(0.225, 0.20, 0.28), V3(0.205, 0.15, 0.47), 0.013, nil, dark, sides: 6)
            m.box(V3(0.205, 0.162, 0.485), V3(0.035, 0.05, 0.035), dark)
            m.box(V3(0, 0, 0.13), V3(0.34, 0.86, 0.06), dark)
            for x in [-0.20, 0.20] { for y in [-0.29, 0.29] { m.wheel(V3(x, y, 0.125), 0.125, 0.09, turn: turn) } }

        case .peopleCarrier:
            m.box(V3(0, 0, 0.175), V3(0.43, 0.98, 0.17), color, top: (0.98, 0.98, 0))
            // One long cabin that runs down into the bonnet.
            m.box(V3(0, -0.06, 0.32), V3(0.41, 0.80, 0.13), glass, top: (0.86, 0.80, -0.055), glow: 0.25)
            m.box(V3(0, -0.12, 0.395), V3(0.345, 0.62, 0.025), color, top: (0.94, 0.95, 0))
            for y in [-0.24, 0.02] { m.box(V3(0, y, 0.32), V3(0.415, 0.03, 0.13), color, top: (0.86, 1, 0)) }
            for x in [-0.15, 0.15] {
                m.bar(V3(x, -0.40, 0.412), V3(x, 0.14, 0.412), 0.008, nil, grey, sides: 6)
                m.box(V3(x, 0.482, 0.205), V3(0.10, 0.03, 0.04), lamp, glow: 0.8)
                m.box(V3(x * 1.15, -0.485, 0.22), V3(0.06, 0.03, 0.08), red, glow: 0.6)
            }
            m.box(V3(0, 0, 0.10), V3(0.44, 1.0, 0.045), dark)
            for x in [-1.0, 1.0] { m.box(V3(0.217 * x, -0.15, 0.225), V3(0.006, 0.34, 0.010), grey) }
            for x in [-0.20, 0.20] { for y in [-0.30, 0.31] { m.wheel(V3(x, y, 0.095), 0.095, 0.07, turn: turn) } }

        case .lorry:
            // The tractor in front, the trailer behind.
            m.box(V3(0, 0.375, 0.135), V3(0.22, 0.24, 0.13), color)
            m.box(V3(0, 0.36, 0.265), V3(0.215, 0.20, 0.14), color, top: (0.94, 0.86, -0.012))
            m.box(V3(0, 0.452, 0.275), V3(0.185, 0.022, 0.08), glass, top: (0.96, 1, -0.012), glow: 0.25)
            m.box(V3(0, 0.375, 0.275), V3(0.222, 0.09, 0.07), glass, top: (0.96, 0.9, 0), glow: 0.25)
            m.box(V3(0, 0.325, 0.355), V3(0.19, 0.13, 0.05), color, top: (0.9, 0.45, -0.03))
            m.box(V3(0, 0.497, 0.145), V3(0.13, 0.012, 0.09), dark)
            m.box(V3(0, 0.495, 0.085), V3(0.22, 0.025, 0.04), grey)
            for x in [-0.088, 0.088] {
                m.box(V3(x, 0.499, 0.115), V3(0.035, 0.012, 0.03), lamp, glow: 0.8)
                m.bar(V3(x * 1.15, 0.235, 0.10), V3(x * 1.15, 0.235, 0.40), 0.011, nil, grey, sides: 8)
                m.box(V3(x, -0.503, 0.12), V3(0.03, 0.012, 0.03), red, glow: 0.6)
            }
            m.box(V3(0, 0.0, 0.085), V3(0.13, 0.86, 0.035), dark)
            m.box(V3(0, -0.145, 0.26), V3(0.225, 0.71, 0.29), white)
            m.box(V3(0, -0.145, 0.165), V3(0.229, 0.712, 0.035), color)
            m.box(V3(0, -0.145, 0.111), V3(0.228, 0.714, 0.012), grey)
            for x in [-0.09, 0.09] { for y in [-0.42, -0.32, -0.22, 0.17, 0.26, 0.42] { m.wheel(V3(x, y, 0.052), 0.052, 0.045, turn: turn) } }

        case .cargoTrain:
            // A diesel engine with two flat wagons of containers.
            m.box(V3(0, 0.33, 0.115), V3(0.185, 0.34, 0.05), dark)
            m.box(V3(0, 0.27, 0.205), V3(0.135, 0.20, 0.13), color)
            m.box(V3(0, 0.455, 0.185), V3(0.135, 0.07, 0.09), color, top: (0.92, 0.75, -0.005))
            m.box(V3(0, 0.395, 0.225), V3(0.178, 0.085, 0.17), color, top: (0.94, 0.9, 0))
            m.box(V3(0, 0.395, 0.262), V3(0.182, 0.088, 0.045), glass, glow: 0.25)
            m.box(V3(0, 0.33, 0.148), V3(0.188, 0.335, 0.018), white)
            for y in [0.22, 0.29] { m.bar(V3(0, y, 0.27), V3(0, y, 0.295), 0.022, nil, dark, sides: 10) }
            for x in [-0.05, 0.05] { m.box(V3(x, 0.493, 0.165), V3(0.028, 0.012, 0.024), lamp, glow: 0.8) }
            let loads = [V3(0.16, 0.42, 0.62), V3(0.86, 0.56, 0.16), V3(0.24, 0.52, 0.40)]
            for (k, y) in [0.0, -0.335].enumerated() {
                m.box(V3(0, y - 0.01, 0.11), V3(0.17, 0.30, 0.03), dark)
                m.box(V3(0, y + 0.158, 0.105), V3(0.03, 0.05, 0.02), dark)
                if k == 0 { container(&m, V3(0, y - 0.01, 0.205), V3(0.16, 0.28, 0.16), loads[0]) } else {
                    container(&m, V3(0, y + 0.064, 0.205), V3(0.16, 0.132, 0.16), color)
                    container(&m, V3(0, y - 0.084, 0.205), V3(0.16, 0.132, 0.16), loads[1])
                }
            }
            for y in [0.23, 0.31, 0.37, 0.44, 0.10, 0.03, -0.05, -0.12, -0.235, -0.305, -0.385, -0.455] {
                for x in [-0.07, 0.07] { m.wheel(V3(x, y, 0.040), 0.040, 0.025, turn: turn) }
            }

        case .van:
            m.box(V3(0, 0, 0.17), V3(0.42, 0.98, 0.20), color, top: (1, 1, 0))
            m.box(V3(0, -0.02, 0.355), V3(0.42, 0.94, 0.17), white, top: (0.90, 0.92, -0.02))
            m.box(V3(0, 0.435, 0.345), V3(0.35, 0.05, 0.12), glass, top: (0.95, 1, -0.02), glow: 0.25)
            for y in [-0.27, 0.0, 0.25] { m.box(V3(0, y, 0.36), V3(0.43, 0.18, 0.09), glass, top: (0.96, 1, 0), glow: 0.25) }
            m.box(V3(0, -0.12, 0.465), V3(0.30, 0.45, 0.05), white, top: (0.9, 0.9, 0))
            for x in [-0.14, 0.14] { m.box(V3(x, 0.49, 0.17), V3(0.08, 0.02, 0.06), lamp, glow: 0.8) }
            for x in [-0.14, 0.14] { m.box(V3(x, -0.49, 0.17), V3(0.06, 0.02, 0.07), red, glow: 0.6) }
            for x in [-0.195, 0.195] { for y in [-0.29, 0.30] { m.wheel(V3(x, y, 0.09), 0.09, 0.07, turn: turn) } }

        case .bus:
            m.box(V3(0, 0, 0.20), V3(0.30, 1.0, 0.24), color)
            m.box(V3(0, 0, 0.375), V3(0.295, 0.99, 0.13), glass, glow: 0.25)
            m.box(V3(0, 0, 0.455), V3(0.30, 1.0, 0.04), color)
            for y in stride(from: -0.40, through: 0.41, by: 0.16) { m.box(V3(0, y, 0.375), V3(0.303, 0.02, 0.13), color) }
            m.box(V3(0, -0.1, 0.49), V3(0.18, 0.4, 0.04), white)
            for x in [-0.10, 0.10] {
                m.box(V3(x, 0.50, 0.14), V3(0.06, 0.02, 0.04), lamp, glow: 0.8)
                m.box(V3(x, -0.50, 0.14), V3(0.06, 0.02, 0.04), red, glow: 0.6)
            }
            for x in [-0.14, 0.14] { for y in [-0.30, 0.32] { m.wheel(V3(x, y, 0.08), 0.08, 0.05, turn: turn) } }

        case .train:
            for (k, y) in [0.31, -0.03, -0.37].enumerated() {
                let front = k == 0
                m.box(V3(0, y, 0.17), V3(0.23, 0.30, 0.18), color, top: (0.98, front ? 0.86 : 1, front ? -0.02 : 0))
                m.box(V3(0, y - (front ? 0.03 : 0), 0.295), V3(0.215, front ? 0.23 : 0.29, 0.08), glass, top: (0.92, front ? 0.85 : 1, front ? -0.015 : 0), glow: 0.25)
                m.box(V3(0, y - (front ? 0.045 : 0), 0.345), V3(0.20, front ? 0.20 : 0.29, 0.025), white)
                m.box(V3(0, y, 0.115), V3(0.235, 0.30, 0.03), white)
                if k > 0 { m.box(V3(0, y + 0.17, 0.16), V3(0.12, 0.05, 0.10), dark) }
                for x in [-0.09, 0.09] { for dy in [-0.09, 0.09] { m.wheel(V3(x, y + dy, 0.045), 0.045, 0.03, turn: turn) } }
            }
            for x in [-0.07, 0.07] { m.box(V3(x, 0.462, 0.14), V3(0.04, 0.02, 0.035), lamp, glow: 0.8) }

        case .plane:
            m.hull([(-0.50, 0.25, 0.012, 0.012), (-0.38, 0.225, 0.040, 0.040), (-0.20, 0.20, 0.062, 0.062), (0.30, 0.20, 0.062, 0.062),
                    (0.42, 0.195, 0.048, 0.048), (0.50, 0.185, 0.012, 0.014)], white, belly: grey)
            for x in [-1.0, 1.0] {
                m.plate([V3(0.04 * x, 0.14, 0.18), V3(0.50 * x, -0.12, 0.215), V3(0.50 * x, -0.19, 0.215), V3(0.04 * x, -0.08, 0.18)], V3(0, 0, 0.018), white)
                m.plate([V3(0.50 * x, -0.12, 0.215), V3(0.515 * x, -0.17, 0.27), V3(0.515 * x, -0.20, 0.27), V3(0.50 * x, -0.19, 0.215)], V3(0.012, 0, 0), color)
                m.plate([V3(0.02 * x, -0.36, 0.24), V3(0.18 * x, -0.45, 0.255), V3(0.18 * x, -0.49, 0.255), V3(0.02 * x, -0.46, 0.24)], V3(0, 0, 0.012), white)
                m.bar(V3(0.20 * x, -0.06, 0.145), V3(0.20 * x, 0.12, 0.145), 0.034, 0.038, color, sides: 10)
                m.bar(V3(0.20 * x, 0.121, 0.145), V3(0.20 * x, 0.125, 0.145), 0.028, nil, dark, sides: 10)
            }
            m.plate([V3(0, -0.34, 0.25), V3(0, -0.46, 0.42), V3(0, -0.51, 0.42), V3(0, -0.48, 0.25)], V3(0.014, 0, 0), color)
            m.box(V3(0, 0.425, 0.222), V3(0.07, 0.05, 0.022), dark, top: (0.7, 0.6, -0.01))
            for x in [-0.0615, 0.0615] { m.box(V3(x, 0.05, 0.212), V3(0.006, 0.56, 0.014), glass) }

        case .helicopter:
            m.ball(V3(0, 0.14, 0.24), V3(0.12, 0.20, 0.125), color, rings: 8, sides: 12)
            m.ball(V3(0, 0.225, 0.25), V3(0.10, 0.135, 0.095), glass, rings: 6, sides: 12, glow: 0.25)
            m.bar(V3(0, 0.02, 0.27), V3(0, -0.46, 0.31), 0.045, 0.015, color)
            m.plate([V3(0, -0.40, 0.30), V3(0, -0.50, 0.42), V3(0, -0.52, 0.42), V3(0, -0.47, 0.28)], V3(0.014, 0, 0), white)
            for x in [-0.10, 0.10] {
                m.bar(V3(x, -0.08, 0.05), V3(x, 0.32, 0.05), 0.012, nil, dark, sides: 6)
                for y in [0.04, 0.20] { m.bar(V3(x, y, 0.05), V3(x * 0.6, y, 0.15), 0.009, nil, dark, sides: 5) }
            }
            m.bar(V3(0, 0.12, 0.35), V3(0, 0.12, 0.40), 0.016, nil, dark)
            m.with(.move(0, 0.12, 0.405) * .turnZ(turn * 1.7)) { m in
                for r in [0.0, .pi / 2] { m.with(.turnZ(r)) { $0.box(V3(0, 0, 0), V3(0.045, 0.92, 0.010), dark) } }
            }
            m.with(.move(0.03, -0.48, 0.35) * .turnX(turn * 2.3)) { $0.box(V3(0, 0, 0), V3(0.008, 0.02, 0.18), dark) }

        case .balloon:
            m.ball(V3(0, 0, 0.66), V3(0.33, 0.33, 0.35), color, rings: 10, sides: 16, stripes: white)
            m.bar(V3(0, 0, 0.27), V3(0, 0, 0.36), 0.07, 0.15, color, sides: 12)
            for x in [-1.0, 1.0] { for y in [-1.0, 1.0] { m.bar(V3(0.055 * x, 0.055 * y, 0.12), V3(0.06 * x, 0.06 * y, 0.29), 0.005, nil, dark, sides: 4) } }
            m.box(V3(0, 0, 0.065), V3(0.12, 0.12, 0.13), wood, top: (1.15, 1.15, 0))
            m.ball(V3(0, 0, 0.21), V3(0.018, 0.018, 0.035), lamp, rings: 4, sides: 6, glow: 1)

        case .rocket:
            m.hull([(-0.36, 0.2, 0.075, 0.075), (-0.10, 0.2, 0.10, 0.10), (0.16, 0.2, 0.095, 0.095)], white, sides: 12)
            m.hull([(0.16, 0.2, 0.095, 0.095), (0.34, 0.2, 0.058, 0.058), (0.48, 0.2, 0.006, 0.006)], color, sides: 12)
            m.ball(V3(0, 0.06, 0.285), V3(0.04, 0.045, 0.022), glass, rings: 5, sides: 10, glow: 0.4)
            for k in 0..<3 {
                m.with(.move(0, 0, 0.2) * .turnY(Double(k) * 2 * .pi / 3)) {
                    $0.plate([V3(0, -0.14, 0.08), V3(0, -0.36, 0.20), V3(0, -0.44, 0.20), V3(0, -0.36, 0.06)], V3(0.018, 0, 0), color)
                }
            }
            let flame = 0.14 + 0.03 * sin(turn * 3)
            m.bar(V3(0, -0.37, 0.2), V3(0, -0.37 - flame, 0.2), 0.055, 0.0, V3(1, 0.62, 0.12), sides: 10, glow: 1)

        case .sailboat:
            m.hull([(-0.44, 0.10, 0.10, 0.055), (-0.15, 0.09, 0.14, 0.075), (0.15, 0.09, 0.12, 0.075), (0.36, 0.105, 0.055, 0.055), (0.48, 0.125, 0.006, 0.015)], color, belly: shade)
            m.box(V3(0, -0.05, 0.155), V3(0.17, 0.62, 0.02), wood, top: (0.9, 0.95, 0))
            m.box(V3(0, 0.02, 0.185), V3(0.12, 0.20, 0.05), white, top: (0.8, 0.8, 0))
            m.bar(V3(0, 0.08, 0.15), V3(0, 0.08, 0.95), 0.010, 0.006, grey, sides: 6)
            let sway = 0.05 * sin(turn * 0.35)
            m.plate([V3(0, 0.065, 0.24), V3(0.05 + sway, -0.38, 0.24), V3(0, 0.065, 0.92)], V3(0.008, 0, 0), white)
            m.plate([V3(0, 0.095, 0.85), V3(0.03 + sway, 0.12, 0.22), V3(0, 0.45, 0.17)], V3(0.008, 0, 0), color)

        case .ship:
            m.hull([(-0.48, 0.09, 0.085, 0.075), (-0.30, 0.09, 0.11, 0.085), (0.20, 0.09, 0.11, 0.085), (0.40, 0.10, 0.055, 0.085), (0.50, 0.125, 0.006, 0.05)], color, belly: dark)
            m.box(V3(0, -0.06, 0.18), V3(0.19, 0.70, 0.05), white, top: (0.96, 0.96, 0))
            m.box(V3(0, -0.07, 0.225), V3(0.165, 0.56, 0.045), white, top: (0.96, 0.96, 0))
            m.box(V3(0, 0.02, 0.265), V3(0.14, 0.32, 0.04), white, top: (0.96, 0.9, -0.01))
            m.box(V3(0, -0.06, 0.183), V3(0.193, 0.62, 0.014), glass)
            m.box(V3(0, -0.07, 0.228), V3(0.168, 0.50, 0.014), glass)
            m.box(V3(0, 0.15, 0.27), V3(0.12, 0.02, 0.02), glass)
            for y in [-0.10, -0.22] {
                m.bar(V3(0, y, 0.24), V3(0, y - 0.02, 0.37), 0.036, 0.032, color, sides: 10)
                m.bar(V3(0, y - 0.02, 0.37), V3(0, y - 0.023, 0.39), 0.033, 0.032, dark, sides: 10)
            }

        case .cargoShip:
            m.hull([(-0.50, 0.085, 0.075, 0.075), (-0.40, 0.08, 0.098, 0.085), (0.30, 0.08, 0.098, 0.085), (0.42, 0.09, 0.055, 0.085), (0.50, 0.115, 0.006, 0.055)], color, belly: V3(0.46, 0.13, 0.11))
            m.box(V3(0, -0.02, 0.160), V3(0.17, 0.80, 0.02), grey)
            // The bridge stands at the back, and everything in front of it is cargo.
            m.box(V3(0, -0.375, 0.245), V3(0.165, 0.085, 0.17), white)
            m.box(V3(0, -0.365, 0.315), V3(0.195, 0.065, 0.03), white)
            m.box(V3(0, -0.331, 0.317), V3(0.18, 0.006, 0.016), glass)
            m.bar(V3(0, -0.445, 0.16), V3(0, -0.45, 0.31), 0.030, 0.026, color, sides: 12)
            m.bar(V3(0, -0.45, 0.31), V3(0, -0.451, 0.33), 0.027, 0.026, dark, sides: 12)
            m.bar(V3(0, -0.375, 0.33), V3(0, -0.375, 0.40), 0.005, nil, dark, sides: 5)
            let paints = [V3(0.80, 0.24, 0.18), V3(0.16, 0.42, 0.62), V3(0.90, 0.62, 0.18), V3(0.24, 0.52, 0.40), V3(0.88, 0.88, 0.86)]
            for bay in 0..<5 {
                for row in 0..<3 {
                    for tier in 0..<(bay == 4 ? 2 : [3, 2, 3, 3][(bay + row) % 4]) {
                        let c = paints[(bay * 2 + row * 3 + tier * 4 + bay * row) % paints.count]
                        container(&m, V3(0.054 * Double(row - 1), -0.245 + 0.128 * Double(bay), 0.196 + 0.052 * Double(tier)), V3(0.050, 0.120, 0.049), c)
                    }
                }
            }
            m.bar(V3(0, 0.40, 0.17), V3(0, 0.40, 0.27), 0.006, nil, white, sides: 5)

        case .speedboat:
            // Planing: the bow rides up out of the water.
            m.with(.move(0, -0.1, 0) * .turnX(0.09)) { m in
                m.hull([(-0.36, 0.085, 0.125, 0.065), (-0.10, 0.085, 0.145, 0.075), (0.20, 0.095, 0.125, 0.070), (0.42, 0.115, 0.062, 0.050), (0.56, 0.135, 0.006, 0.012)], color, belly: white)
                m.plate([V3(-0.118, -0.35, 0.142), V3(0.118, -0.35, 0.142), V3(0.135, -0.10, 0.150), V3(0.112, 0.20, 0.158), V3(0.055, 0.42, 0.160), V3(0, 0.54, 0.150),
                         V3(-0.055, 0.42, 0.160), V3(-0.112, 0.20, 0.158), V3(-0.135, -0.10, 0.150)], V3(0, 0, 0.022), white)
                m.box(V3(0, -0.10, 0.166), V3(0.19, 0.36, 0.014), dark)
                m.box(V3(0, -0.235, 0.190), V3(0.18, 0.07, 0.05), color, top: (0.95, 0.7, -0.01))
                m.box(V3(0, 0.125, 0.205), V3(0.20, 0.07, 0.08), glass, top: (0.80, 0.25, -0.045), glow: 0.25)
                m.box(V3(0, 0.30, 0.170), V3(0.035, 0.22, 0.012), color, top: (0.5, 0.9, 0))
                m.box(V3(0, -0.40, 0.165), V3(0.075, 0.075, 0.12), dark, top: (0.85, 0.8, 0))
                m.box(V3(0, -0.405, 0.075), V3(0.03, 0.045, 0.09), grey)
                var p = Person(hip: V3(-0.045, -0.115, 0.215), hands: (V3(-0.085, 0.045, 0.275), V3(-0.005, 0.045, 0.275)), top: V3(0.98, 0.72, 0.18))
                p.scale = 0.52
                p.lean = 0.12
                p.shortSleeves = true
                p.accent = white
                p.head = .cap
                p.build(&m)
            }
            // White water behind, and at the sides where the hull meets it.
            let foam = V3(0.97, 0.98, 1.0), churn = 0.012 * sin(turn * 2.1)
            for (x, y, r) in [(-0.05, -0.50, 0.055), (0.05, -0.52, 0.050), (0, -0.58, 0.045), (-0.085, -0.60, 0.035), (0.085, -0.62, 0.035)] {
                m.ball(V3(x, y, 0.015), V3(r, r * 1.3, r * 0.7 + churn * (x < 0 ? 1 : -1)), foam, rings: 6, sides: 10, glow: 0.4)
            }
            for x in [-1.0, 1.0] { m.tube([V3(0.085 * x, 0.14, 0.020), V3(0.125 * x, -0.12, 0.020), V3(0.165 * x, -0.42, 0.012)], [0.014, 0.034 + churn, 0.010], foam, sides: 8) }

        case .kayak:
            m.hull([(-0.50, 0.085, 0.004, 0.008), (-0.25, 0.06, 0.055, 0.042), (0, 0.06, 0.075, 0.05), (0.25, 0.06, 0.055, 0.042), (0.50, 0.085, 0.004, 0.008)], color, belly: shade)
            m.ball(V3(0, -0.02, 0.10), V3(0.05, 0.09, 0.018), dark, rings: 4)
            let paddle = M4.move(0, 0.13, 0.265) * .turnY(0.50 * sin(turn * 0.5)) * .turnZ(0.30 * cos(turn * 0.5))
            var p = Person(hip: V3(0, -0.05, 0.125), hands: (paddle.point(V3(-0.115, 0, 0)), paddle.point(V3(0.115, 0, 0))), top: white)
            p.scale = 0.80
            p.lean = 0.10
            p.accent = color
            p.head = .cap
            p.build(&m)
            // A life jacket.
            m.with(p.frame) { $0.body([(0.02, 0, 0.06, 0.05), (0.02, 0, 0.098, 0.076), (0.10, 0.002, 0.100, 0.078), (0.20, 0.002, 0.100, 0.076), (0.255, 0, 0.074, 0.062), (0.27, 0, 0.05, 0.045)], V3(0.98, 0.72, 0.18), sides: 24) }
            m.with(paddle) { m in
                m.bar(V3(-0.27, 0, 0), V3(0.27, 0, 0), 0.008, nil, dark, sides: 6)
                for x in [-0.30, 0.30] { m.ball(V3(x, 0, 0), V3(0.06, 0.008, 0.028), V3(0.98, 0.78, 0.15), rings: 4, sides: 8) }
            }

        case .bike, .mountainBike:
            let rough = self == .mountainBike
            for y in [-0.27, 0.27] { spokedWheel(&m, y: y, r: 0.185, turn: turn, tyre: rough ? 0.025 : 0.013) }
            let b = V3(0, -0.03, 0.17), seat = V3(0, -0.12, 0.43), head = V3(0, 0.19, 0.42)
            for (p, q) in [(b, seat), (seat * 0.92 + b * 0.08, head), (b, head), (V3(0, -0.27, 0.185), b), (V3(0, -0.27, 0.185), seat * 0.9 + b * 0.1), (V3(0, 0.27, 0.185), head)] {
                m.bar(p, q, rough ? 0.017 : 0.013, nil, color, sides: 6)
            }
            if rough {
                // Suspension: two fork legs in front and a shock in the frame.
                for x in [-0.034, 0.034] {
                    m.bar(V3(x, 0.27, 0.185), V3(x, 0.235, 0.30), 0.017, nil, dark, sides: 8)
                    m.bar(V3(x, 0.235, 0.30), V3(x, 0.20, 0.405), 0.011, nil, V3(0.90, 0.74, 0.36), sides: 8)
                }
                m.box(V3(0, 0.20, 0.405), V3(0.09, 0.03, 0.022), dark)
                m.bar(V3(0, -0.075, 0.30), V3(0, 0.03, 0.375), 0.019, 0.012, dark, sides: 8)
            }
            m.box(V3(0, -0.13, 0.45), V3(0.06, 0.13, 0.025), dark, top: (0.8, 1, 0))
            m.bar(head, V3(0, 0.21, 0.50), 0.012, nil, dark, sides: 6)
            let reach = rough ? 0.165 : 0.12
            m.bar(V3(-reach, 0.22, 0.50), V3(reach, 0.22, 0.50), 0.012, nil, dark, sides: 6)
            var p = Person(hip: V3(0, -0.125, 0.515), hands: (V3(0.005 - reach, 0.215, 0.508), V3(reach - 0.005, 0.215, 0.508)), top: rough ? V3(0.24, 0.27, 0.32) : color)
            p.scale = 0.86
            p.lean = 0.72
            p.shortSleeves = true
            p.shorts = true
            p.bottoms = V3(0.13, 0.14, 0.19)
            p.accent = white
            p.soles = color
            p.head = rough ? .skiHelmet : .helmet
            if rough {
                p.lean = 0.60
                p.accent = color
                p.gloves = dark
                p.shoes = dark
            }
            let crank = turn * 0.6
            func pedal(_ a: Double) -> V3 { b + V3(0, sin(a), cos(a)) * 0.075 }
            func foot(_ side: Double, _ a: Double) -> Person.Foot { .init(at: pedal(a) + V3(0.052 * side, -0.035, 0.034), pitch: -0.12 - 0.15 * sin(a + 0.8)) }
            p.feet = (foot(-1, crank + .pi), foot(1, crank))
            m.wheel(b, 0.036, 0.012, turn: crank, tyre: grey)
            for (side, a) in [(-1.0, crank + .pi), (1.0, crank)] {
                let q = pedal(a)
                m.bar(b + V3(0.016 * side, 0, 0), q + V3(0.022 * side, 0, 0), 0.007, nil, dark, sides: 6)
                m.box(q + V3(0.052 * side, 0, 0), V3(0.05, 0.05, 0.010), dark)
            }
            p.build(&m)
            // A small pack for water.
            if rough { m.with(p.frame) { $0.pillow(V3(0, -0.085, 0.17), V3(0.062, 0.036, 0.105), color, soft: 0.6) } }

        case .motorbike:
            for y in [-0.29, 0.31] { m.wheel(V3(0, y, 0.15), 0.15, 0.075, turn: turn) }
            m.box(V3(0, 0, 0.19), V3(0.13, 0.28, 0.15), grey, top: (0.9, 0.8, 0))
            m.box(V3(0, 0.07, 0.32), V3(0.14, 0.26, 0.12), color, top: (0.7, 0.75, -0.02))
            m.box(V3(0, -0.17, 0.33), V3(0.12, 0.28, 0.05), dark, top: (0.85, 0.9, -0.01))
            m.box(V3(0, -0.34, 0.35), V3(0.08, 0.10, 0.05), color, top: (0.7, 0.8, -0.02))
            for x in [-0.05, 0.05] { m.bar(V3(x, 0.31, 0.15), V3(x, 0.20, 0.42), 0.014, nil, grey, sides: 6) }
            m.bar(V3(-0.15, 0.17, 0.44), V3(0.15, 0.17, 0.44), 0.013, nil, dark, sides: 6)
            m.ball(V3(0, 0.27, 0.37), V3(0.05, 0.03, 0.05), lamp, glow: 0.8)
            m.bar(V3(0.09, -0.36, 0.17), V3(0.09, 0.0, 0.13), 0.026, 0.018, grey)
            var p = Person(hip: V3(0, -0.17, 0.415), hands: (V3(-0.140, 0.165, 0.452), V3(0.140, 0.165, 0.452)), top: V3(0.20, 0.21, 0.25))
            p.scale = 0.84
            p.lean = 0.74
            p.knees = 0.03
            p.gloves = dark
            p.shoes = dark
            p.soles = grey
            p.accent = color
            p.head = .skiHelmet
            p.feet = (.init(at: V3(-0.095, -0.03, 0.170)), .init(at: V3(0.095, -0.03, 0.170)))
            p.build(&m)

        case .walker, .backpacker, .trekker, .hitchhiker, .runner: onFoot(&m, color, turn)
        case .skier: onSkis(&m, color, turn)

        case .arrow:
            m.plate([V3(0, 0.50, 0.12), V3(0.34, -0.42, 0.12), V3(0, -0.22, 0.12), V3(-0.34, -0.42, 0.12)], V3(0, 0, 0.10), color)
            m.plate([V3(0, 0.36, 0.175), V3(0.22, -0.28, 0.175), V3(0, -0.14, 0.175), V3(-0.22, -0.28, 0.175)], V3(0, 0, 0.012), white)
        }
        return m
    }

    /// A ribbed steel box.
    private func container(_ m: inout Mesh, _ c: V3, _ size: V3, _ color: V3) {
        m.box(c, size, color)
        let ribs = max(2, Int(size.y / 0.045)), pitch = size.y / Double(ribs)
        for k in 0..<ribs { m.box(c + V3(0, -size.y / 2 + pitch * (Double(k) + 0.5), 0), V3(size.x * 1.02, pitch * 0.45, size.z * 0.80), color * 0.86) }
    }

    private func spokedWheel(_ m: inout Mesh, y: Double, r: Double, turn: Double, tyre thick: Double = 0.013) {
        let tyre = V3(0.10, 0.10, 0.12), spoke = V3(0.75, 0.77, 0.80)
        m.with(.move(0, y, r) * .turnX(-turn)) { m in
            let n = 18
            func p(_ k: Int) -> V3 { V3(0, cos(Double(k) / Double(n) * 2 * .pi) * r, sin(Double(k) / Double(n) * 2 * .pi) * r) * 0.95 }
            for k in 0..<n { m.bar(p(k), p(k + 1), thick, nil, tyre, sides: thick > 0.02 ? 8 : 5) }
            for k in stride(from: 0, to: n, by: 3) { m.bar(.zero, p(k), 0.004, nil, spoke, sides: 3) }
        }
    }
}

/// A picture of a model for a button: flat shapes from back to front, in a square from 0 to 1.
struct ModelIcon: Sendable {
    struct Shape: Sendable {
        let corners: [SIMD2<Double>]
        let color: V3
    }
    let shapes: [Shape]

    init(_ kind: ModelKind, color: RGB) {
        let turn = M4.turnX(-1.05) * .turnZ(kind == .walker || kind == .runner ? 2.6 : kind == .hitchhiker || kind == .trekker ? 3.6 : 2.25)
        let light = unit(V3(-0.4, 0.75, 0.6))
        var faces: [(depth: Double, corners: [V3], color: V3)] = []
        var box = Box.empty
        for f in kind.mesh(color: color.vector, turn: 0.9).faces {
            // Rounded parts are made of slivers; buttons are small enough to do with their average light.
            let c = [f.p0, f.p1, f.p2].map { turn.point($0) }
            for p in c { box.add(p.x, p.y) }
            let n = unit(cross(c[1] - c[0], c[2] - c[0]))
            guard n.z > 0 else { continue }
            let shown = f.color * mix(0.5 + 0.6 * max(0, dot(n, light)), 1.05, f.glow)
            faces.append(((c[0].z + c[1].z + c[2].z) / 3, c, V3(min(shown.x, 1), min(shown.y, 1), min(shown.z, 1))))
        }
        faces.sort { $0.depth < $1.depth }
        let size = max(box.maxX - box.minX, box.maxY - box.minY)
        let cx = (box.minX + box.maxX) / 2, cy = (box.minY + box.maxY) / 2
        shapes = faces.map { f in Shape(corners: f.corners.map { SIMD2(0.5 + ($0.x - cx) / size, 0.5 - ($0.y - cy) / size) }, color: f.color) }
    }
}
