import CoreVideo
import Metal
import UIKit

/// Paints a `FrameScene`: the map, line and model with the graphics chip, then text and pins on top.
/// Not thread-safe: use it from one queue.
final class FrameRenderer {
    enum Trouble: LocalizedError {
        case noGraphics, failed
        var errorDescription: String? {
            switch self {
            case .noGraphics: "This device's graphics can't be used."
            case .failed: "The picture couldn't be drawn."
            }
        }
    }

    private static let code = """
    #include <metal_stdlib>
    using namespace metal;

    struct ColorIn { float4 position; float4 color; };
    struct ColorOut { float4 position [[position]]; float4 color; };

    vertex ColorOut colorVertex(uint id [[vertex_id]], const device ColorIn *corners [[buffer(0)]]) {
        ColorOut out;
        out.position = corners[id].position;
        out.color = corners[id].color;
        return out;
    }

    fragment float4 colorFragment(ColorOut in [[stage_in]]) { return in.color; }

    struct Corner { float u; float v; float height; float shade; float x; float y; float z; float spare; };
    struct TileInfo { float4 a; float4 b; float4 c; float4 d; float4 ballA; float4 ballB; float4 ballC; float4 ballD; float4 part; float4 haze; float4 fog; };
    struct TileOut { float4 position [[position]]; float2 place; float shade; float away; };

    vertex TileOut tileVertex(uint id [[vertex_id]], const device Corner *corners [[buffer(0)]], constant TileInfo &tile [[buffer(1)]]) {
        Corner c = corners[id];
        TileOut out;
        out.position = tile.a * c.u + tile.b * c.v + tile.c * c.height + tile.d
            + (tile.ballA * c.x + tile.ballB * c.y + tile.ballC * c.z) * (1.0 + c.height * tile.fog.w) + tile.ballD;
        out.place = tile.part.xy + float2(c.u, c.v) * tile.part.z;
        out.shade = 1.0 + (c.shade - 1.0) * tile.fog.z;
        out.away = out.position.w;
        return out;
    }

    fragment float4 tileFragment(TileOut in [[stage_in]], constant TileInfo &tile [[buffer(1)]], texture2d<float> map [[texture(0)]]) {
        constexpr sampler smooth_sampler(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
        float3 color = map.sample(smooth_sampler, in.place).rgb * in.shade * tile.haze.w;
        float fog = clamp((in.away - tile.fog.x) / (tile.fog.y - tile.fog.x), 0.0, 1.0);
        return float4(mix(color, tile.haze.rgb, fog), 1.0);
    }

    struct StickerOut { float4 position [[position]]; float2 place; };

    vertex StickerOut stickerVertex(uint id [[vertex_id]], constant float4 *corners [[buffer(0)]]) {
        StickerOut out;
        out.position = corners[id];
        out.place = float2(id & 1, id >> 1);
        return out;
    }

    fragment float4 stickerFragment(StickerOut in [[stage_in]], texture2d<float> picture [[texture(0)]]) {
        constexpr sampler smooth_sampler(filter::linear, mip_filter::linear, address::clamp_to_edge, max_anisotropy(8));
        return picture.sample(smooth_sampler, in.place);
    }

    fragment float4 spriteFragment(StickerOut in [[stage_in]], texture2d<float> picture [[texture(0)]], constant float &strength [[buffer(0)]]) {
        constexpr sampler smooth_sampler(filter::linear, address::clamp_to_edge);
        return picture.sample(smooth_sampler, in.place) * strength;
    }
    """

    /// The same layout as `TileInfo` in the code above.
    private struct TileInfo {
        var a, b, c, d: SIMD4<Float>
        var ballA, ballB, ballC, ballD: SIMD4<Float>
        /// Which part of the picture to show: where it starts, and how much of it.
        var part: SIMD4<Float>
        var haze: SIMD4<Float>
        var fog: SIMD4<Float>
    }

    /// The shapes of the land. Shared by everything that draws the same video at once, so each is only made once.
    private final class Hills: @unchecked Sendable {
        struct Shape {
            let sources: [TileID?]
            let corners: MTLBuffer
        }
        let lock = NSLock()
        var made: [TileID: Shape] = [:]
        var indices: MTLBuffer?
        var count = 0
    }

    /// What a pixel buffer needs so that it can be drawn into directly.
    static let bufferKind: [String: Any] = [kCVPixelBufferMetalCompatibilityKey as String: true, kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any]()]

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let colorPipeline: MTLRenderPipelineState
    private let tilePipeline: MTLRenderPipelineState
    private let stickerPipeline: MTLRenderPipelineState
    private let spritePipeline: MTLRenderPipelineState
    private let ignoreDepth: MTLDepthStencilState
    private let readDepth: MTLDepthStencilState
    private let writeDepth: MTLDepthStencilState
    private let flatCorners: MTLBuffer
    private let flatIndices: MTLBuffer
    private let hills: Hills
    private let rounds: Hills
    private let sprites: OverlaySprites
    private var surfaces: CVMetalTextureCache?
    private let plain: MTLTexture
    private var smoothColor: MTLTexture?
    private var smoothDepth: MTLTexture?
    private var result: MTLTexture?

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw Trouble.noGraphics }
        self.device = device
        self.queue = queue
        let library = try device.makeLibrary(source: Self.code, options: nil)

        func pipeline(_ vertex: String, _ fragment: String, blends: Bool) throws -> MTLRenderPipelineState {
            let d = MTLRenderPipelineDescriptor()
            d.vertexFunction = library.makeFunction(name: vertex)
            d.fragmentFunction = library.makeFunction(name: fragment)
            d.rasterSampleCount = 4
            d.depthAttachmentPixelFormat = .depth32Float
            let color = d.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            if blends {
                color.isBlendingEnabled = true
                color.sourceRGBBlendFactor = .one
                color.sourceAlphaBlendFactor = .one
                color.destinationRGBBlendFactor = .oneMinusSourceAlpha
                color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            }
            return try device.makeRenderPipelineState(descriptor: d)
        }
        colorPipeline = try pipeline("colorVertex", "colorFragment", blends: true)
        tilePipeline = try pipeline("tileVertex", "tileFragment", blends: false)
        stickerPipeline = try pipeline("stickerVertex", "stickerFragment", blends: true)
        spritePipeline = try pipeline("stickerVertex", "spriteFragment", blends: true)
        hills = Hills()
        rounds = Hills()
        sprites = OverlaySprites(device)
        CVMetalTextureCacheCreate(nil, nil, device, nil, &surfaces)

        func depth(_ compare: MTLCompareFunction, write: Bool) throws -> MTLDepthStencilState {
            let d = MTLDepthStencilDescriptor()
            d.depthCompareFunction = compare
            d.isDepthWriteEnabled = write
            guard let state = device.makeDepthStencilState(descriptor: d) else { throw Trouble.noGraphics }
            return state
        }
        ignoreDepth = try depth(.always, write: false)
        readDepth = try depth(.lessEqual, write: false)
        writeDepth = try depth(.lessEqual, write: true)

        let flat = TileMesh.flat
        guard let corners = device.makeBuffer(bytes: flat.corners, length: flat.corners.count * MemoryLayout<TileMesh.Corner>.stride, options: .storageModeShared),
              let indices = device.makeBuffer(bytes: flat.triangles, length: flat.triangles.count * 2, options: .storageModeShared) else { throw Trouble.noGraphics }
        flatCorners = corners
        flatIndices = indices

        // Stands in for map that hasn't arrived yet.
        let one = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: 1, mipmapped: false)
        guard let plain = device.makeTexture(descriptor: one) else { throw Trouble.noGraphics }
        var grey: [UInt8] = [150, 140, 132, 255]
        plain.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &grey, bytesPerRow: 4)
        self.plain = plain
    }

    /// Another one to draw with at the same time. Quick to make: it shares everything that doesn't change.
    init(like other: FrameRenderer) {
        device = other.device
        queue = other.queue
        colorPipeline = other.colorPipeline
        tilePipeline = other.tilePipeline
        stickerPipeline = other.stickerPipeline
        spritePipeline = other.spritePipeline
        hills = other.hills
        rounds = other.rounds
        sprites = other.sprites
        ignoreDepth = other.ignoreDepth
        readDepth = other.readDepth
        writeDepth = other.writeDepth
        flatCorners = other.flatCorners
        flatIndices = other.flatIndices
        plain = other.plain
        CVMetalTextureCacheCreate(nil, nil, other.device, nil, &surfaces)
    }

    /// Draws into `buffer` (32-bit BGRA). `picture` gives a tile's texture.
    func draw(_ scene: FrameScene, land: TerrainMap, font: VideoSettings.Font, sticker: MTLTexture?, into buffer: CVPixelBuffer, picture: (TileID) -> MTLTexture?) throws {
        let work = try encode(scene, land, font, sticker, buffer, picture)
        work.commands.commit()
        work.commands.waitUntilCompleted()
        try finish(work, buffer)
    }

    /// The same, leaving the processor to others while the graphics chip is at it.
    func drawAsync(_ scene: FrameScene, land: TerrainMap, font: VideoSettings.Font, sticker: MTLTexture?, into buffer: CVPixelBuffer, picture: (TileID) -> MTLTexture?) async throws {
        let work = try autoreleasepool { try encode(scene, land, font, sticker, buffer, picture) }
        await withCheckedContinuation { (go: CheckedContinuation<Void, Never>) in
            work.commands.addCompletedHandler { _ in go.resume() }
            work.commands.commit()
        }
        try finish(work, buffer)
    }

    private struct Work: @unchecked Sendable {
        let commands: MTLCommandBuffer
        /// The buffer's own memory as a texture, to be kept until the drawing is done. Without it, the picture is copied over.
        let surface: CVMetalTexture?
    }

    private func finish(_ work: Work, _ buffer: CVPixelBuffer) throws {
        guard work.commands.status == .completed else { throw Trouble.failed }
        guard work.surface == nil else { return }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let result, let base = CVPixelBufferGetBaseAddress(buffer) else { throw Trouble.failed }
        result.getBytes(base, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), from: MTLRegionMake2D(0, 0, result.width, result.height), mipmapLevel: 0)
    }

    private func surface(_ buffer: CVPixelBuffer, _ width: Int, _ height: Int) -> (CVMetalTexture, MTLTexture)? {
        guard let surfaces, CVPixelBufferGetIOSurface(buffer) != nil else { return nil }
        let use = [kCVMetalTextureUsage as String: NSNumber(value: MTLTextureUsage.renderTarget.rawValue)] as CFDictionary
        var made: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(nil, surfaces, buffer, use, .bgra8Unorm, width, height, 0, &made)
        guard let made, let texture = CVMetalTextureGetTexture(made), texture.usage.contains(.renderTarget) else { return nil }
        return (made, texture)
    }

    private func encode(_ scene: FrameScene, _ land: TerrainMap, _ font: VideoSettings.Font, _ sticker: MTLTexture?, _ buffer: CVPixelBuffer, _ picture: (TileID) -> MTLTexture?) throws -> Work {
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        try prepare(width, height)
        let surface = surface(buffer, width, height)
        if surface == nil, result == nil { result = try Self.target(device, width, height) }
        guard let result = surface?.1 ?? result, let smoothColor, let smoothDepth, let commands = queue.makeCommandBuffer() else { throw Trouble.failed }

        let pass = MTLRenderPassDescriptor()
        let color = pass.colorAttachments[0]!
        color.texture = smoothColor
        color.resolveTexture = result
        color.loadAction = .clear
        color.storeAction = .multisampleResolve
        color.clearColor = MTLClearColor(red: scene.haze.red, green: scene.haze.green, blue: scene.haze.blue, alpha: 1)
        let depth = pass.depthAttachment!
        depth.texture = smoothDepth
        depth.loadAction = .clear
        depth.storeAction = .dontCare
        depth.clearDepth = 1
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { throw Trouble.failed }

        encoder.setRenderPipelineState(colorPipeline)
        encoder.setDepthStencilState(ignoreDepth)
        paint(scene.sky, encoder)

        encoder.setRenderPipelineState(tilePipeline)
        encoder.setDepthStencilState(writeDepth)
        for tile in scene.tiles {
            let (texture, part) = find(tile.pick.id, picture)
            var info = TileInfo(a: tile.matrix.0, b: tile.matrix.1, c: tile.matrix.2, d: tile.matrix.3,
                                ballA: scene.ball.0, ballB: scene.ball.1, ballC: scene.ball.2, ballD: scene.ball.3, part: part,
                                haze: SIMD4(SIMD3<Float>(scene.haze.vector), Float(scene.light)),
                                fog: SIMD4(Float(scene.fog.start), Float(scene.fog.end), Float(scene.relief), Float(scene.ballHeight)))
            encoder.setVertexBytes(&info, length: MemoryLayout<TileInfo>.stride, index: 1)
            encoder.setFragmentBytes(&info, length: MemoryLayout<TileInfo>.stride, index: 1)
            encoder.setFragmentTexture(texture, index: 0)
            if scene.relief > 0, tile.pick.id.z >= TerrainMap.minZoom + 2, let (shape, indices, count) = hill(tile.pick.id, land) {
                encoder.setVertexBuffer(shape, offset: 0, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: count, indexType: .uint16, indexBuffer: indices, indexBufferOffset: 0)
            } else if scene.isRound, let (shape, indices, count) = hill(tile.pick.id, nil) {
                encoder.setVertexBuffer(shape, offset: 0, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: count, indexType: .uint16, indexBuffer: indices, indexBufferOffset: 0)
            } else {
                encoder.setVertexBuffer(flatCorners, offset: 0, index: 0)
                encoder.drawIndexedPrimitives(type: .triangle, indexCount: 6, indexType: .uint16, indexBuffer: flatIndices, indexBufferOffset: 0)
            }
        }

        encoder.setRenderPipelineState(colorPipeline)
        encoder.setDepthStencilState(readDepth)
        paint(scene.line, encoder)
        encoder.setDepthStencilState(writeDepth)
        paint(scene.model, encoder)
        if let shape = scene.sticker, let sticker {
            encoder.setRenderPipelineState(stickerPipeline)
            encoder.setDepthStencilState(readDepth)
            shape.corners.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.setFragmentTexture(sticker, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        overlay(scene.overlay, font, Double(width), Double(height), encoder)
        encoder.endEncoding()
        return Work(commands: commands, surface: surface?.0)
    }

    private func overlay(_ items: [OverlayItem], _ font: VideoSettings.Font, _ width: Double, _ height: Double, _ encoder: MTLRenderCommandEncoder) {
        encoder.setDepthStencilState(ignoreDepth)
        /// `left` and `top` from the place itself, in pixels of the sprite; `size` is how large it's wanted.
        func show(_ sprite: OverlaySprites.Sprite, _ x: Double, _ y: Double, left: Double, size: Double, alpha: Double, turn: Double = 0, mirrored: Bool = false) {
            let k = size / sprite.size, c = cos(turn), s = sin(turn), flip = mirrored ? -1.0 : 1
            var corners: [SIMD4<Float>] = []
            for i in 0..<4 {
                let a = (left + (i & 1 == 1 ? sprite.width : 0)) * k * flip, b = (i >> 1 == 1 ? 0.5 : -0.5) * sprite.height * k
                let px = x + a * c - b * s, py = y + a * s + b * c
                corners.append(SIMD4(Float(px / width * 2 - 1), Float(1 - py / height * 2), 0, 1))
            }
            var strength = Float(clamp(alpha, 0, 1))
            encoder.setRenderPipelineState(spritePipeline)
            corners.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.setFragmentBytes(&strength, length: MemoryLayout<Float>.stride, index: 0)
            encoder.setFragmentTexture(sprite.texture, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
        for step in OverlayMesh.build(items, width: width, height: height) {
            switch step {
            case .shapes(let corners):
                encoder.setRenderPipelineState(colorPipeline)
                paint(corners, encoder)
            case .text(let t):
                guard let sprite = sprites.text(t, font) else { continue }
                let left = switch t.align {
                case .left: -sprite.pad
                case .centre: -sprite.pad - sprite.text / 2
                case .right: -sprite.pad - sprite.text
                }
                show(sprite, t.x, t.y, left: left, size: t.size, alpha: t.ink.alpha, turn: t.turn, mirrored: t.mirrored)
            case .logo(let x, let y, let high, let ink, let shadow):
                guard let sprite = sprites.logo(height: high, ink: ink, shadow: shadow) else { continue }
                show(sprite, x, y, left: -sprite.pad, size: high, alpha: ink.alpha)
            }
        }
    }

    /// The same picture without the graphics chip, which apps may only use while they're on the screen.
    static func draw(_ scene: FrameScene, with soft: SoftRenderer, land: TerrainMap, font: VideoSettings.Font, sticker: PictureData?, into buffer: CVPixelBuffer, picture: (TileID) -> PictureData?) throws {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer), CVPixelBufferGetWidth(buffer) == soft.width, CVPixelBufferGetHeight(buffer) == soft.height else { throw Trouble.failed }
        let row = CVPixelBufferGetBytesPerRow(buffer)
        soft.draw(scene, land: land, sticker: sticker, into: base, bytesPerRow: row, picture: picture)
        try overlay(scene, font, base, soft.width, soft.height, row)
    }

    private static func overlay(_ scene: FrameScene, _ font: VideoSettings.Font, _ base: UnsafeMutableRawPointer, _ width: Int, _ height: Int, _ row: Int) throws {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { throw Trouble.failed }
        OverlayPainter.paint(scene.overlay, font: font, in: context, width: CGFloat(width), height: CGFloat(height))
    }

    /// When memory runs short.
    func forget() {
        sprites.forget()
        for h in [hills, rounds] {
            h.lock.lock()
            h.made = [:]
            h.lock.unlock()
        }
    }

    private func paint(_ corners: [ColorVertex], _ encoder: MTLRenderCommandEncoder) {
        guard !corners.isEmpty,
              let buffer = device.makeBuffer(bytes: corners, length: corners.count * MemoryLayout<ColorVertex>.stride, options: .storageModeShared) else { return }
        encoder.setVertexBuffer(buffer, offset: 0, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: corners.count)
    }

    /// The tile's own picture or, until it's there, part of a coarser one.
    private func find(_ id: TileID, _ picture: (TileID) -> MTLTexture?) -> (MTLTexture, SIMD4<Float>) {
        var z = id.z
        while z >= TilePicker.minZoom {
            let a = id.ancestor(z)
            if let t = picture(a) {
                let n = 1 << (id.z - z), size = 1 / Float(n)
                return (t, SIMD4(Float(id.x - a.x * n) * size, Float(id.y - a.y * n) * size, size, 0))
            }
            z -= 1
        }
        return (plain, SIMD4(0, 0, 1, 0))
    }

    /// The tile's shape: with hills, or level (for the ball) without `land`.
    private func hill(_ id: TileID, _ land: TerrainMap?) -> (MTLBuffer, MTLBuffer, Int)? {
        let store = land == nil ? rounds : hills, sources = land?.sources(of: id) ?? []
        store.lock.lock()
        if let h = store.made[id], h.sources == sources, let i = store.indices {
            defer { store.lock.unlock() }
            return (h.corners, i, store.count)
        }
        store.lock.unlock()
        let mesh = land.map { TileMesh(id, $0) } ?? TileMesh(round: id)
        guard let corners = device.makeBuffer(bytes: mesh.corners, length: mesh.corners.count * MemoryLayout<TileMesh.Corner>.stride, options: .storageModeShared) else { return nil }
        store.lock.lock()
        defer { store.lock.unlock() }
        if store.indices == nil {
            store.indices = device.makeBuffer(bytes: mesh.triangles, length: mesh.triangles.count * 2, options: .storageModeShared)
            store.count = mesh.triangles.count
        }
        guard let indices = store.indices else { return nil }
        if store.made.count > 300 { store.made = [:] }
        store.made[id] = .init(sources: sources, corners: corners)
        return (corners, indices, store.count)
    }

    private func prepare(_ width: Int, _ height: Int) throws {
        if let smoothColor, smoothColor.width == width, smoothColor.height == height { return }
        func texture(_ format: MTLPixelFormat) throws -> MTLTexture {
            let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: false)
            d.usage = .renderTarget
            d.textureType = .type2DMultisample
            d.sampleCount = 4
            // Lives only while the picture is drawn, inside the graphics chip.
            d.storageMode = .memoryless
            guard let t = device.makeTexture(descriptor: d) else { throw Trouble.failed }
            return t
        }
        result = nil
        smoothColor = try texture(.bgra8Unorm)
        smoothDepth = try texture(.depth32Float)
    }

    private static func target(_ device: MTLDevice, _ width: Int, _ height: Int) throws -> MTLTexture {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
        d.usage = .renderTarget
        d.storageMode = .shared
        guard let t = device.makeTexture(descriptor: d) else { throw Trouble.failed }
        return t
    }
}
