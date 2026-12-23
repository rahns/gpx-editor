import Foundation

extension Mesh {
    /// A smooth tube along a curve through the given points, with round ends.
    mutating func tube(_ points: [V3], _ radii: [Double], _ color: V3, sides: Int = 14, steps: Int = 5) {
        // Fill in the curve.
        var path: [(p: V3, r: Double)] = []
        for i in 0..<(points.count - 1) {
            let a = points[max(i - 1, 0)], b = points[i], c = points[i + 1], d = points[min(i + 2, points.count - 1)]
            for k in 0..<steps {
                let t = Double(k) / Double(steps), t2 = t * t, t3 = t2 * t
                let one = b * 2 + (c - a) * t, two = (a * 2 - b * 5 + c * 4 - d) * t2, three = (b * 3 - a - c * 3 + d) * t3
                path.append(((one + two + three) * 0.5, mix(radii[i], radii[i + 1], smooth(t))))
            }
        }
        path.append((points.last!, radii.last!))
        func along(_ i: Int) -> V3 { unit(path[min(i + 1, path.count - 1)].p - path[max(i - 1, 0)].p) }

        var rings: [[V3]] = []
        var n0 = along(0)
        n0 = unit(cross(n0, abs(n0.x) < 0.8 ? V3(1, 0, 0) : V3(0, 1, 0)))
        func ring(_ p: V3, _ r: Double, _ d: V3) {
            // Carried along the curve, so the skin doesn't twist.
            n0 = unit(n0 - d * dot(n0, d))
            let n1 = cross(d, n0)
            rings.append((0..<sides).map { k in
                let t = Double(k) / Double(sides) * 2 * .pi
                return p + (n0 * cos(t) + n1 * sin(t)) * r
            })
        }
        let caps = [1.0, 0.92, 0.7, 0.38]
        for c in caps { ring(path[0].p - along(0) * path[0].r * c, max(path[0].r * (1 - c * c).squareRoot(), 1e-5), along(0)) }
        for i in path.indices { ring(path[i].p, path[i].r, along(i)) }
        let end = path.count - 1
        for c in caps.reversed() { ring(path[end].p + along(end) * path[end].r * c, max(path[end].r * (1 - c * c).squareRoot(), 1e-5), along(end)) }
        skin(rings, { _, _ in color })
    }

    /// A box with everything rounded off, like a cushion. `soft` 1 is a ball, near 0 a box.
    mutating func pillow(_ c: V3, _ half: V3, _ color: V3, soft: Double = 0.5, rings: Int = 12, sides: Int = 24) {
        func bend(_ v: Double) -> Double { (v < 0 ? -1 : 1) * pow(abs(v), soft) }
        skin((0...rings).map { i in
            let v = -Double.pi / 2 + Double(i) / Double(rings) * .pi
            let flat = max(bend(cos(v)), 1e-4)
            return (0..<sides).map { k in
                let u = Double(k) / Double(sides) * 2 * .pi
                return c + V3(half.x * flat * bend(cos(u)), half.y * flat * bend(sin(u)), half.z * bend(sin(v)))
            }
        }, { _, _ in color })
    }
}

/// Someone made of smooth shapes. Hands and feet are put where they should be; knees and elbows follow.
/// About one unit tall at scale 1.
struct Person {
    enum Head { case hair, headband, cap, sunHat, backwardsCap, helmet, skiHelmet }

    struct Foot {
        /// The ankle.
        var at: V3
        /// Toes up, in radians.
        var pitch = 0.0
    }

    var hip: V3
    var scale = 1.0
    /// Forwards, in radians.
    var lean = 0.0
    var hands: (left: V3, right: V3)
    var feet: (left: Foot, right: Foot)?
    var top: V3
    var bottoms = V3(0.17, 0.20, 0.28)
    var shoes = V3(0.95, 0.95, 0.96)
    var soles = V3(0.98, 0.55, 0.25)
    var accent = V3(1, 1, 1)
    var shortSleeves = false
    var shorts = false
    var gloves: V3?
    var head = Head.hair
    var knees = 0.012

    static let skin = V3(0.91, 0.69, 0.54)
    static let thigh = 0.245, shin = 0.232, upperArm = 0.150, foreArm = 0.140

    /// From the body's own space (hips at the centre, spine up) to the model's.
    var frame: M4 { .move(hip.x, hip.y, hip.z) * .turnX(-lean) * .scale(scale) }

    func shoulder(_ side: Double) -> V3 { frame.point(V3(0.092 * side, 0, 0.262)) }

    /// Where the middle joint of a two-part limb goes, bending towards `to`.
    private static func joint(_ a: V3, _ b: V3, _ one: Double, _ two: Double, _ to: V3) -> (joint: V3, end: V3) {
        let gap = b - a, full = one + two
        let far = clamp(length(of: gap), abs(one - two) * 1.02 + 1e-6, full * 0.998), d = unit(gap)
        let x = (one * one - two * two + far * far) / (2 * far)
        let out = unit(to - d * dot(to, d))
        return (a + d * x + out * max(one * one - x * x, 0).squareRoot(), a + d * far)
    }

    func build(_ m: inout Mesh) {
        let k = scale
        if let feet {
            for (side, foot) in [(-1.0, feet.left), (1.0, feet.right)] {
                let from = frame.point(V3(0.044 * side, 0, -0.030))
                let (knee, ankle) = Self.joint(from, foot.at, Self.thigh * k, Self.shin * k, V3(knees * side * 10, 1, 0.15))
                let calf = mix3(knee, ankle, 0.35) + unit(cross(ankle - knee, V3(1, 0, 0))) * 0.006 * k
                if shorts {
                    m.tube([knee, calf, ankle], [0.031 * k, 0.031 * k, 0.018 * k], Self.skin)
                    m.tube([from, mix3(from, knee, 0.5), mix3(from, knee, 0.80)], [0.050 * k, 0.051 * k, 0.046 * k], bottoms)
                    m.tube([mix3(from, knee, 0.6), knee], [0.037 * k, 0.031 * k], Self.skin)
                    m.tube([mix3(knee, ankle, 0.80), ankle], [0.0215 * k, 0.020 * k], accent)
                } else {
                    m.tube([from, mix3(from, knee, 0.5), knee, calf, mix3(knee, ankle, 0.93)], [0.050 * k, 0.048 * k, 0.038 * k, 0.036 * k, 0.026 * k], bottoms)
                    m.tube([mix3(knee, ankle, 0.9), ankle], [0.017 * k, 0.017 * k], Self.skin)
                }
                m.with(.move(ankle.x, ankle.y, ankle.z) * .turnX(foot.pitch) * .scale(k)) { m in
                    m.pillow(V3(0, 0.033, -0.026), V3(0.030, 0.074, 0.013), soles, soft: 0.6)
                    m.pillow(V3(0, 0.030, -0.010), V3(0.027, 0.068, 0.021), shoes, soft: 0.75)
                    m.pillow(V3(0, -0.006, 0.006), V3(0.025, 0.031, 0.024), shoes, soft: 0.8)
                }
            }
        }

        m.with(frame) { m in
            m.body([(-0.062, 0, 0.002, 0.002), (-0.056, 0, 0.045, 0.034), (-0.035, 0, 0.078, 0.056), (-0.01, 0, 0.076, 0.054), (0.03, 0, 0.066, 0.044), (0.032, 0, 0.002, 0.002)], bottoms, sides: 20)
            // One smooth top, from the hem over the shoulders to the collar.
            m.body([(-0.030, 0, 0.070, 0.048), (-0.042, 0.002, 0.094, 0.070), (-0.030, 0.002, 0.097, 0.072), (0.0, 0.001, 0.094, 0.069), (0.05, 0, 0.086, 0.062), (0.11, 0.003, 0.088, 0.063), (0.17, 0.005, 0.098, 0.067),
                    (0.22, 0.003, 0.105, 0.065), (0.252, 0, 0.102, 0.057), (0.276, -0.002, 0.084, 0.050), (0.292, -0.002, 0.060, 0.044), (0.306, 0, 0.044, 0.041),
                    (0.322, 0.002, 0.041, 0.040), (0.326, 0.002, 0.034, 0.034), (0.318, 0.002, 0.002, 0.002)], top, sides: 24)
            m.tube([V3(0, 0.000, 0.29), V3(0, 0.008, 0.36)], [0.030, 0.029], Self.skin)
            m.with(.move(0, 0.014, 0.405) * .turnX(lean * 0.75)) { (m: inout Mesh) in headShape(&m) }
        }

        for (side, hand) in [(-1.0, hands.left), (1.0, hands.right)] {
            let from = shoulder(side)
            let (elbow, wrist) = Self.joint(from, hand, Self.upperArm * k, Self.foreArm * k, V3(0.55 * side, -1, -0.45))
            if shortSleeves {
                m.tube([mix3(from, elbow, 0.5), elbow, mix3(elbow, wrist, 0.4), wrist], [0.024 * k, 0.0215 * k, 0.0215 * k, 0.0145 * k], Self.skin)
                m.tube([from, mix3(from, elbow, 0.62)], [0.035 * k, 0.032 * k], top)
            } else {
                m.tube([from, mix3(from, elbow, 0.55), elbow, mix3(elbow, wrist, 0.45), mix3(elbow, wrist, 0.86)], [0.037 * k, 0.033 * k, 0.028 * k, 0.0265 * k, 0.021 * k], top)
            }
            // A loose fist around whatever it holds, with a thumb.
            let along = unit(wrist - elbow), palm = gloves ?? Self.skin
            let grow = gloves == nil ? k : k * 1.2
            m.tube([mix3(elbow, wrist, 0.82), wrist], [0.0155 * k, 0.0165 * grow], palm)
            m.ball(wrist, V3(0.0205, 0.024, 0.0235) * grow, palm, rings: 10, sides: 14)
            m.tube([wrist - V3(0.014 * side * grow, 0, -0.006 * grow), wrist - V3(0.015 * side * grow, 0, -0.012 * grow) + along * 0.018 * grow], [0.0085 * grow, 0.0075 * grow], palm, sides: 8, steps: 2)
        }
    }

    private func mix3(_ a: V3, _ b: V3, _ f: Double) -> V3 { a + (b - a) * f }

    /// Around the middle of the head.
    private func headShape(_ m: inout Mesh) {
        let hair = V3(0.21, 0.13, 0.09), dark = V3(0.12, 0.12, 0.15)
        // Narrower at the chin.
        m.body([(-0.076, 0.012, 0.002, 0.002), (-0.073, 0.012, 0.022, 0.024), (-0.060, 0.008, 0.040, 0.044), (-0.035, 0.002, 0.054, 0.060), (0.0, 0, 0.061, 0.067),
                (0.035, -0.002, 0.057, 0.064), (0.060, -0.003, 0.040, 0.046), (0.072, -0.003, 0.018, 0.021), (0.075, -0.003, 0.002, 0.002)], Self.skin, sides: 22)
        for x in [-0.061, 0.061] { m.ball(V3(x, -0.004, -0.008), V3(0.007, 0.013, 0.017), Self.skin) }
        m.ball(V3(0, 0.068, -0.014), V3(0.0085, 0.010, 0.012), Self.skin)
        if head != .skiHelmet {
            for x in [-0.023, 0.023] { m.ball(V3(x, 0.0615, 0.006), V3(0.0065, 0.005, 0.0085), dark) }
        }
        func hairCap(_ lift: Double) {
            m.with(.move(0, -0.012, 0.012 + lift) * .turnX(0.42)) { m in
                // Cut off along a line from the forehead to the neck.
                m.body([(-0.020, -0.004, 0.030, 0.030), (-0.022, -0.002, 0.066, 0.070), (0.0, 0, 0.0685, 0.0735), (0.03, 0, 0.063, 0.069), (0.055, 0, 0.044, 0.050), (0.068, 0, 0.020, 0.024), (0.071, 0, 0.002, 0.002)], hair, sides: 24)
            }
            m.pillow(V3(0, -0.044, -0.024), V3(0.052, 0.028, 0.040), hair, soft: 0.85)
        }
        func dome(_ color: V3, _ grow: Double, _ base: Double) {
            m.body([(base, -0.003, 0.040, 0.045), (base, -0.003, 0.0655 * grow, 0.072 * grow), (base + 0.022, -0.003, 0.066 * grow, 0.0725 * grow), (base + 0.048, -0.004, 0.054 * grow, 0.060 * grow),
                    (base + 0.066, -0.004, 0.034 * grow, 0.038 * grow), (base + 0.074, -0.004, 0.012, 0.013), (base + 0.075, -0.004, 0.002, 0.002)], color, sides: 24)
        }
        switch head {
        case .hair:
            hairCap(0)
        case .headband:
            hairCap(0)
            m.body([(0.012, -0.003, 0.05, 0.05), (0.012, -0.002, 0.0655, 0.0715), (0.034, -0.003, 0.0650, 0.0715), (0.034, -0.003, 0.05, 0.05)], accent, sides: 24)
        case .cap:
            hairCap(-0.012)
            dome(accent, 1.03, 0.014)
            m.with(.move(0, 0.078, 0.018) * .turnX(-0.10)) { (m: inout Mesh) in m.pillow(.zero, V3(0.044, 0.044, 0.005), accent * 0.92, soft: 0.8) }
        case .sunHat:
            hairCap(-0.012)
            dome(accent, 1.05, 0.016)
            m.body([(0.016, -0.003, 0.05, 0.05), (0.013, -0.003, 0.112, 0.118), (0.021, -0.003, 0.113, 0.119), (0.026, -0.003, 0.068, 0.075)], accent, sides: 28)
            m.body([(0.024, -0.003, 0.05, 0.05), (0.024, -0.003, 0.0705, 0.0775), (0.038, -0.003, 0.0705, 0.0775), (0.038, -0.003, 0.05, 0.05)], accent * 0.55, sides: 28)
        case .backwardsCap:
            hairCap(-0.010)
            // A bit of fringe under the edge.
            for (x, turn) in [(-0.030, 0.5), (-0.006, 0.2), (0.022, -0.3)] { m.tube([V3(x, 0.052, 0.040), V3(x + 0.008 * turn, 0.066, 0.024)], [0.012, 0.006], hair, sides: 8, steps: 2) }
            dome(accent, 1.04, 0.020)
            m.with(.move(0, -0.082, 0.006) * .turnX(0.32)) { (m: inout Mesh) in m.pillow(.zero, V3(0.045, 0.040, 0.005), accent * 0.92, soft: 0.8) }
            m.ball(V3(0, -0.004, 0.096), V3(0.007, 0.007, 0.004), accent * 0.8)
        case .helmet:
            hairCap(-0.014)
            m.with(.move(0, -0.006, 0.014) * .turnX(0.10)) { m in
                m.body([(0.0, 0, 0.05, 0.05), (0.0, 0, 0.071, 0.088), (0.02, 0, 0.0735, 0.092), (0.046, -0.002, 0.062, 0.079), (0.066, -0.004, 0.040, 0.052), (0.076, -0.006, 0.014, 0.018), (0.077, -0.006, 0.002, 0.002)], accent, sides: 24)
                for x in [-0.030, 0, 0.030] { m.tube([V3(x, 0.052, 0.054 - abs(x) * 0.25), V3(x, 0.0, 0.074 - abs(x) * 0.32), V3(x, -0.055, 0.050 - abs(x) * 0.25)], [0.006, 0.007, 0.006], dark, sides: 8) }
            }
        case .skiHelmet:
            m.body([(-0.034, -0.012, 0.05, 0.045), (-0.034, -0.012, 0.068, 0.062), (0.0, -0.006, 0.0725, 0.0745), (0.030, -0.004, 0.071, 0.0765), (0.058, -0.004, 0.053, 0.059), (0.076, -0.004, 0.026, 0.030), (0.082, -0.004, 0.002, 0.002)], accent, sides: 24)
            m.pillow(V3(0, 0.050, 0.006), V3(0.055, 0.031, 0.022), V3(0.15, 0.16, 0.20), soft: 0.7)
            m.pillow(V3(0, 0.058, 0.006), V3(0.048, 0.029, 0.017), V3(1.0, 0.60, 0.20), soft: 0.75)
        }
    }

    // MARK: Moves

    /// On foot. `phase` goes round once every two steps.
    static func striding(_ phase: Double, running: Bool, top: V3) -> Person {
        func foot(_ p: Double, _ side: Double) -> Foot {
            let y = sin(p) * (running ? 0.25 : 0.155)
            // The foot swings forward in the air and goes back on the ground.
            let air = max(0, cos(p + (running ? 0.75 : 0.35)))
            let back = max(0, -sin(p))
            let pitch = running ? -back * 0.75 - air * 0.45 + max(0, sin(p)) * 0.25 : -back * 0.55 + max(0, sin(p)) * 0.28
            return Foot(at: V3(0.046 * side, y + (running ? -0.02 : 0), 0.040 + air * (running ? 0.20 : 0.055) + back * (running ? 0.05 : 0.030)), pitch: pitch)
        }
        let bounce = running ? 0.030 * abs(cos(phase)) : 0.012 * abs(cos(phase))
        var p = Person(hip: V3(0, 0, (running ? 0.478 : 0.492) + bounce), hands: (.zero, .zero), top: top)
        p.lean = running ? 0.20 : 0.05
        p.feet = (foot(phase, -1), foot(phase + .pi, 1))
        func hand(_ side: Double) -> V3 {
            // The opposite arm goes with each leg.
            let s = sin(phase + (side < 0 ? .pi : 0)), from = p.shoulder(side)
            return running ? from + V3(-0.030 * side * (1 + max(s, 0)), 0.095 + 0.125 * s, -0.115 + 0.085 * s) : from + V3(0.028 * side, 0.022 + 0.115 * s, -0.272 + 0.030 * abs(s))
        }
        p.hands = (hand(-1), hand(1))
        return p
    }
}

extension ModelKind {
    func onFoot(_ m: inout Mesh, _ color: V3, _ turn: Double) {
        let phase = turn * 0.8
        var p = Person.striding(phase, running: self == .runner, top: color)
        switch self {
        case .runner:
            p.shortSleeves = true
            p.shorts = true
            p.head = .headband
            p.soles = color
            p.bottoms = V3(0.13, 0.14, 0.19)
        case .backpacker:
            p.head = .backwardsCap
            p.accent = V3(0.13, 0.14, 0.17)
            p.lean = 0.12
            p.top = V3(0.95, 0.94, 0.91)
            p.shortSleeves = true
            p.shorts = true
            p.bottoms = V3(0.23, 0.27, 0.25)
            p.shoes = V3(0.18, 0.19, 0.22)
            p.soles = color
            // One hand hooked under the shoulder strap.
            p.hands.left = p.frame.point(V3(-0.070, 0.112, 0.190))
        case .trekker:
            p.head = .sunHat
            p.accent = V3(0.78, 0.70, 0.54)
            p.lean = 0.14
            p.bottoms = V3(0.36, 0.33, 0.27)
            p.shoes = V3(0.42, 0.27, 0.17)
            p.soles = V3(0.16, 0.15, 0.15)
            // The hands swing with the poles.
            for side in [-1.0, 1.0] {
                let s = sin(phase + (side < 0 ? .pi : 0)), hand = p.shoulder(side) + V3(0.050 * side, 0.150 + 0.060 * s, -0.150 + 0.018 * s)
                if side < 0 { p.hands.left = hand } else { p.hands.right = hand }
            }
        case .hitchhiker:
            p.head = .hair
            p.lean = 0.02
            p.bottoms = V3(0.22, 0.32, 0.47)
            p.soles = V3(0.94, 0.94, 0.95)
            p.shoes = V3(0.75, 0.22, 0.18)
            // One arm out over the road, the other holding a sign to the chest.
            p.hands = (p.frame.point(V3(-0.085, 0.150, 0.085)), p.shoulder(1) + V3(0.262, 0.045, 0.030 + 0.012 * sin(phase * 0.5)))
        default:
            p.head = .cap
            p.accent = V3(0.96, 0.96, 0.95)
        }
        p.build(&m)
        if self == .trekker {
            for (side, hand) in [(-1.0, p.hands.left), (1.0, p.hands.right)] {
                // Planted while the hand moves back, lifted on the way forward.
                let c = cos(phase + (side < 0 ? .pi : 0)), tip = V3(hand.x + 0.015 * side, hand.y - 0.10, 0.012 + 0.05 * max(0, c))
                let d = unit(tip - hand)
                m.tube([hand - d * 0.045, hand + d * 0.030], [0.012, 0.011], V3(0.20, 0.18, 0.17), sides: 10, steps: 2)
                m.tube([hand + d * 0.02, tip], [0.0070, 0.0055], V3(0.72, 0.74, 0.79), sides: 8, steps: 1)
                m.tube([tip - d * 0.050, tip - d * 0.046], [0.020, 0.020], color, sides: 12, steps: 1)
            }
            m.with(p.frame * .turnX(-0.04)) { m in
                // Taller than a backpacker's, with a sleeping mat rolled up underneath.
                m.pillow(V3(0, -0.118, 0.190), V3(0.092, 0.062, 0.180), color * 0.80, soft: 0.5, rings: 18, sides: 30)
                m.pillow(V3(0, -0.108, 0.375), V3(0.078, 0.054, 0.034), color * 0.62, soft: 0.6)
                m.tube([V3(-0.115, -0.135, 0.002), V3(0.115, -0.135, 0.002)], [0.038, 0.038], V3(0.30, 0.52, 0.62), sides: 16, steps: 1)
                straps(&m, color * 0.45)
            }
        }
        if self == .hitchhiker {
            // The thumb.
            let hand = p.hands.right, palm = Person.skin
            m.tube([hand + V3(-0.004, 0.008, 0.012), hand + V3(-0.002, 0.012, 0.058)], [0.0105, 0.0090], palm, sides: 10, steps: 2)
            // Cardboard, with a line of big letters nobody can read from up here.
            m.with(p.frame * .move(-0.015, 0.158, 0.150) * .turnX(-0.12)) { m in
                m.box(.zero, V3(0.215, 0.010, 0.135), V3(0.80, 0.62, 0.40))
                for (x, w) in [(0.066, 0.030), (0.022, 0.034), (-0.022, 0.026), (-0.064, 0.034)] {
                    m.box(V3(x, 0.006, 0.0), V3(w, 0.004, 0.066), V3(0.16, 0.13, 0.12))
                }
            }
            m.with(p.frame * .turnX(-0.04)) { m in
                m.pillow(V3(0, -0.105, 0.165), V3(0.080, 0.050, 0.130), V3(0.22, 0.24, 0.29), soft: 0.6, rings: 16, sides: 26)
                straps(&m, V3(0.15, 0.16, 0.20))
            }
        }
        guard self == .backpacker else { return }
        m.with(p.frame * .turnX(-0.04)) { m in
            // One clean, rounded pack with a pocket and two straps.
            m.pillow(V3(0, -0.118, 0.165), V3(0.094, 0.064, 0.165), color, soft: 0.55, rings: 18, sides: 30)
            m.pillow(V3(0, -0.170, 0.110), V3(0.062, 0.024, 0.070), color * 0.82, soft: 0.6)
            straps(&m, color * 0.62)
        }
    }

    private func straps(_ m: inout Mesh, _ color: V3) {
        for x in [-1.0, 1.0] {
            m.tube([V3(0.050 * x, -0.070, 0.275), V3(0.057 * x, -0.030, 0.305), V3(0.064 * x, 0.030, 0.290), V3(0.071 * x, 0.070, 0.225), V3(0.082 * x, 0.064, 0.145), V3(0.096 * x, 0.005, 0.085), V3(0.078 * x, -0.065, 0.065)],
                   [0.014, 0.015, 0.015, 0.014, 0.012, 0.010, 0.010], color, sides: 12)
        }
    }

    func onSkis(_ m: inout Mesh, _ color: V3, _ turn: Double) {
        let dark = V3(0.13, 0.14, 0.18), sway = sin(turn * 0.25)
        let ski = V3(0.96, 0.96, 0.97)
        for x in [-0.062, 0.062] {
            // Flat, with tips that curve up.
            let line: [(Double, Double)] = [(-0.46, 0.022), (-0.42, 0.013), (0.0, 0.013), (0.38, 0.013), (0.46, 0.026), (0.515, 0.058)]
            for (a, b) in zip(line, line.dropFirst()) {
                let w = 0.029, narrow = b.0 > 0.5 ? 0.012 : w
                m.plate([V3(x - w, a.0, a.1), V3(x + w, a.0, a.1), V3(x + narrow, b.0, b.1), V3(x - narrow, b.0, b.1)], V3(0, 0, 0.012), b.0 > 0.4 || a.0 < -0.42 ? color : ski)
            }
            m.pillow(V3(x, -0.02, 0.030), V3(0.022, 0.085, 0.012), dark, soft: 0.4)
        }
        var p = Person(hip: V3(0.030 * sway, -0.105, 0.425), hands: (.zero, .zero), top: color)
        p.lean = 0.55
        p.feet = (.init(at: V3(-0.062, -0.045, 0.078)), .init(at: V3(0.062, -0.045, 0.078)))
        p.shoes = dark
        p.soles = V3(0.40, 0.42, 0.48)
        p.accent = V3(0.97, 0.97, 0.97)
        p.gloves = dark
        p.head = .skiHelmet
        p.hands = (V3(-0.165, 0.185, 0.500 + 0.018 * sway), V3(0.165, 0.185, 0.500 - 0.018 * sway))
        p.build(&m)
        for side in [-1.0, 1.0] {
            // The pole runs through the fist: grip on top, trailing back to a basket above the snow.
            let hand = side < 0 ? p.hands.left : p.hands.right
            let d = unit(V3(0.10 * side, -0.62, -0.62)), tip = hand + d * 0.56
            m.tube([hand - d * 0.040, hand + d * 0.036], [0.0115, 0.0105], V3(0.25, 0.26, 0.31), sides: 10, steps: 2)
            m.tube([hand + d * 0.02, tip], [0.0062, 0.0050], V3(0.72, 0.74, 0.79), sides: 8, steps: 1)
            m.tube([tip - d * 0.050, tip - d * 0.046], [0.024, 0.024], color, sides: 14, steps: 1)
        }
    }
}
