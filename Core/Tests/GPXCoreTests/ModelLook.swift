import XCTest
@testable import GPXCore

/// Draws models from several sides to look at while working on them: MODEL_LOOK=folder MODELS=walker,skier
final class ModelLook: XCTestCase {
    func testModels() throws {
        guard let out = ProcessInfo.processInfo.environment["MODEL_LOOK"] else { throw XCTSkip("Only for looking at models.") }
        let names = (ProcessInfo.processInfo.environment["MODELS"] ?? "").split(separator: ",").map(String.init)
        let n = 420, light = unit(V3(-0.45, 0.6, 0.75))
        for kind in ModelKind.allCases where names.isEmpty || names.contains(kind.rawValue) {
            for (k, side) in [2.5, 0.65, 1.57, 3.14, 5.6].enumerated() {
                let mesh = kind.mesh(color: V3(0.93, 0.27, 0.18), turn: 0.9 + Double(k) * 1.1)
                let view = M4.turnX(-1.15) * .turnZ(side)
                var pixels = [UInt8](repeating: 0xD8, count: n * n * 3), depth = [Double](repeating: -9, count: n * n)
                for f in mesh.faces {
                    let p = [f.p0, f.p1, f.p2].map { q -> V3 in let v = view.point(q - V3(0, 0, 0.45)); return V3((v.x * 0.85 + 0.5) * Double(n), (0.5 - v.y * 0.85) * Double(n), v.z) }
                    let flat = unit(cross(f.p1 - f.p0, f.p2 - f.p0))
                    let ns = f.normals.map { [$0.0, $0.1, $0.2] } ?? [flat, flat, flat]
                    let area = (p[1].x - p[0].x) * (p[2].y - p[0].y) - (p[2].x - p[0].x) * (p[1].y - p[0].y)
                    guard abs(area) > 1e-9 else { continue }
                    let xs = p.map(\.x), ys = p.map(\.y)
                    for y in min(n - 1, max(0, Int(ys.min()!)))...min(n - 1, max(0, Int(ys.max()!) + 1)) {
                        for x in min(n - 1, max(0, Int(xs.min()!)))...min(n - 1, max(0, Int(xs.max()!) + 1)) {
                            let X = Double(x) + 0.5, Y = Double(y) + 0.5
                            let b = ((X - p[0].x) * (p[2].y - p[0].y) - (p[2].x - p[0].x) * (Y - p[0].y)) / area
                            let c = ((p[1].x - p[0].x) * (Y - p[0].y) - (X - p[0].x) * (p[1].y - p[0].y)) / area, a = 1 - b - c
                            guard a >= 0, b >= 0, c >= 0 else { continue }
                            let z = p[0].z * a + p[1].z * b + p[2].z * c
                            guard z > depth[y * n + x] else { continue }
                            depth[y * n + x] = z
                            let normal = unit(ns[0] * a + ns[1] * b + ns[2] * c)
                            let color = f.color * mix(0.52 + 0.60 * max(0, dot(normal, light)), 1.05, f.glow)
                            for i in 0..<3 { pixels[(y * n + x) * 3 + i] = UInt8(clamp(color[i], 0, 1) * 255) }
                        }
                    }
                }
                try (Data("P6 \(n) \(n) 255\n".utf8) + Data(pixels)).write(to: URL(fileURLWithPath: "\(out)/\(kind.rawValue)-\(k).ppm"))
            }
        }
    }
}
