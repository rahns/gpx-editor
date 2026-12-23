import Metal
import UIKit

/// Pictures of text, made once and then moved, turned, faded and scaled by the graphics chip. Setting text and
/// blurring its shadow again for every frame took most of the time a frame needed.
final class OverlaySprites: @unchecked Sendable {
    struct Sprite {
        let texture: MTLTexture
        /// Pixels in the picture.
        let width, height: Double
        /// From the left of the picture to where the text begins, and how wide the text is.
        let pad, text: Double
        /// The size it was drawn at.
        let size: Double
    }

    private struct Key: Hashable {
        let string: String
        let style: VideoSettings.Font
        let weight: OverlayItem.Weight
        let size: Double
        let color: UInt32
        let shadow: Bool
    }

    private let device: MTLDevice
    private let lock = NSLock()
    private var made: [Key: (sprite: Sprite, used: Int)] = [:]
    private var clock = 0, bytes = 0
    private static let most = 64_000_000

    init(_ device: MTLDevice) { self.device = device }

    func forget() {
        lock.lock()
        made = [:]
        bytes = 0
        lock.unlock()
    }

    func text(_ t: OverlayItem.Text, _ style: VideoSettings.Font) -> Sprite? {
        let round = OverlayMesh.roundSize(t.size)
        // Twice as large, so it stays sharp wherever it lands between two pixels.
        let size = round > 160 ? round : round * 2
        return get(Key(string: t.string, style: style, weight: t.weight, size: size, color: UInt32(t.ink.color.hex), shadow: t.shadow)) {
            let wide = Double((t.string as NSString).size(withAttributes: [.font: OverlayPainter.font(style, size, t.weight)]).width)
            let pad = (t.shadow ? size * 0.24 : size * 0.06) + 3
            return self.make(wide + 2 * pad, size * 1.5 + 2 * pad, pad, wide, size, style) { _, h in
                .text(.init(string: t.string, x: pad, y: h / 2, size: size, weight: t.weight, ink: .init(t.ink.color), align: .left, shadow: t.shadow))
            }
        }
    }

    func logo(height: Double, ink: OverlayItem.Ink, shadow: Bool) -> Sprite? {
        let image = MapsLogo.image, size = height * 2
        // Another one once Apple's own has arrived.
        return get(Key(string: image == nil ? "logo?" : "logo", style: .modern, weight: .regular, size: size, color: UInt32(ink.color.hex), shadow: shadow)) {
            let wide = image.map { size * Double($0.size.width / $0.size.height) } ?? size * 5, pad = size * 0.25 + 3
            return self.make(wide + 2 * pad, size * 1.4 + 2 * pad, pad, wide, size, .modern) { _, h in
                .logo(x: pad, y: h / 2, height: size, ink: .init(ink.color), shadow: shadow)
            }
        }
    }

    private func get(_ key: Key, _ make: () -> Sprite?) -> Sprite? {
        lock.lock()
        clock += 1
        if let s = made[key]?.sprite {
            made[key]?.used = clock
            lock.unlock()
            return s
        }
        lock.unlock()
        guard let s = make() else { return nil }
        lock.lock()
        defer { lock.unlock() }
        func size(_ s: Sprite) -> Int { Int(s.width * s.height) * 4 }
        if let old = made[key]?.sprite { bytes -= size(old) }
        made[key] = (s, clock)
        bytes += size(s)
        if bytes > Self.most {
            for (key, old) in made.sorted(by: { $0.value.used < $1.value.used }) where bytes > Self.most * 2 / 3 {
                made[key] = nil
                bytes -= size(old.sprite)
            }
        }
        return s
    }

    private func make(_ wide: Double, _ high: Double, _ pad: Double, _ text: Double, _ size: Double, _ style: VideoSettings.Font,
                      _ item: (Double, Double) -> OverlayItem) -> Sprite? {
        let w = Int(wide.rounded(.up)), h = Int(high.rounded(.up))
        // As large as any chip here takes.
        guard w > 0, h > 0, w <= 8192, h <= 8192, let context = PictureData.context(w, h) else { return nil }
        context.clear(CGRect(x: 0, y: 0, width: w, height: h))
        OverlayPainter.paint([item(Double(w), Double(h))], font: style, in: context, width: CGFloat(w), height: CGFloat(h))
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let data = context.data, let texture = device.makeTexture(descriptor: d) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0, withBytes: data, bytesPerRow: context.bytesPerRow)
        return Sprite(texture: texture, width: Double(w), height: Double(h), pad: pad, text: text, size: size)
    }
}
