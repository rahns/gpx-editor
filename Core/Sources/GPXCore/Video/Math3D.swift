import Foundation

typealias V3 = SIMD3<Double>
typealias V4 = SIMD4<Double>

func dot(_ a: V3, _ b: V3) -> Double { (a * b).sum() }
func cross(_ a: V3, _ b: V3) -> V3 {
    V3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}
func length(of a: V3) -> Double { dot(a, a).squareRoot() }
func unit(_ a: V3) -> V3 {
    let l = length(of: a)
    return l > 0 ? a / l : a
}
func mix(_ a: Double, _ b: Double, _ f: Double) -> Double { a + (b - a) * f }
func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }
/// 0 to 1 with a soft start and end.
func smooth(_ v: Double) -> Double {
    let t = clamp(v, 0, 1)
    return t * t * (3 - 2 * t)
}

/// A 4×4 matrix, column by column.
struct M4: Sendable {
    var a, b, c, d: V4

    static let identity = M4(a: V4(1, 0, 0, 0), b: V4(0, 1, 0, 0), c: V4(0, 0, 1, 0), d: V4(0, 0, 0, 1))

    static func * (m: M4, v: V4) -> V4 { m.a * v.x + m.b * v.y + m.c * v.z + m.d * v.w }
    static func * (m: M4, n: M4) -> M4 { M4(a: m * n.a, b: m * n.b, c: m * n.c, d: m * n.d) }

    func point(_ p: V3) -> V3 {
        let r = a * p.x + b * p.y + c * p.z + d
        return V3(r.x, r.y, r.z)
    }

    static func move(_ x: Double, _ y: Double, _ z: Double) -> M4 {
        var m = identity
        m.d = V4(x, y, z, 1)
        return m
    }
    static func scale(_ s: Double) -> M4 { M4(a: V4(s, 0, 0, 0), b: V4(0, s, 0, 0), c: V4(0, 0, s, 0), d: V4(0, 0, 0, 1)) }
    static func turnX(_ r: Double) -> M4 {
        M4(a: V4(1, 0, 0, 0), b: V4(0, cos(r), sin(r), 0), c: V4(0, -sin(r), cos(r), 0), d: V4(0, 0, 0, 1))
    }
    static func turnY(_ r: Double) -> M4 {
        M4(a: V4(cos(r), 0, -sin(r), 0), b: V4(0, 1, 0, 0), c: V4(sin(r), 0, cos(r), 0), d: V4(0, 0, 0, 1))
    }
    static func turnZ(_ r: Double) -> M4 {
        M4(a: V4(cos(r), sin(r), 0, 0), b: V4(-sin(r), cos(r), 0, 0), c: V4(0, 0, 1, 0), d: V4(0, 0, 0, 1))
    }
}
