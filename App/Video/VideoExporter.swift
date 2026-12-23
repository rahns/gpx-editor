import AVFoundation
import Photos
import UIKit

/// Makes the video files.
enum VideoExporter {
    struct Piece: Sendable {
        var title: String
        var from: Double
        var to: Double
    }

    enum Trouble: LocalizedError {
        case writer(String?), noAccess
        var errorDescription: String? {
            switch self {
            case .writer(let why): "The video couldn't be written. \(why ?? "")"
            case .noAccess: "GPX to Reel isn't allowed to add to Photos. You can change that in Settings, or use Share instead."
            }
        }
    }

    /// `progress` gets the part that's done, from 0 to 1.
    static func make(_ source: FrameSource, _ studio: Studio, _ pieces: [Piece], name: String,
                     progress: @escaping @MainActor @Sendable (Double) -> Void) async throws -> [URL] {
        // Its own renderer: the preview has another size.
        let renderer = try FrameRenderer()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Videos", isDirectory: true)
        // Earlier videos were saved or shared, or weren't wanted.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let total = pieces.reduce(0) { $0 + frames($1, source.settings.fps) }
        var done = 0, urls: [URL] = []
        do {
            for (i, piece) in pieces.enumerated() {
                let title = pieces.count == 1 ? name : String(format: "%02d ", i + 1) + piece.title
                let url = folder.appendingPathComponent(clean(title) + ".mp4")
                try await write(piece, to: url, source, studio, renderer) {
                    done += 1
                    if done % 3 == 0 { await progress(Double(done) / Double(total)) }
                }
                urls.append(url)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return urls
    }

    private static func frames(_ p: Piece, _ fps: Int) -> Int { max(1, Int(((p.to - p.from) * Double(fps)).rounded())) }

    private static func clean(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let s = name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Reel" : String(s.prefix(80))
    }

    /// Waits while downloading isn't allowed, instead of giving up.
    @MainActor private static func hills(_ ids: Set<TileID>, _ studio: Studio) async throws {
        while true {
            do { return try await studio.lands.load(ids) } catch {
                guard Connection.shared.isBlocked else { throw error }
                try await Connection.shared.waitUntilAllowed()
            }
        }
    }

    private static func write(_ piece: Piece, to url: URL, _ source: FrameSource, _ studio: Studio, _ renderer: FrameRenderer,
                              _ step: () async -> Void) async throws {
        let s = source.settings, width = Int(source.maker.width), height = Int(source.maker.height)
        // The older format stops at 4096 pixels.
        let codec: AVVideoCodecType = s.hevc || max(width, height) > 4096 ? .hevc : .h264
        let bits = Double(width * height * s.fps) * (codec == .hevc ? 0.20 : 0.28)
        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
            ],
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(min(bits, 90_000_000)),
                AVVideoExpectedSourceFrameRateKey: s.fps,
                AVVideoMaxKeyFrameIntervalKey: s.fps,
            ],
        ])
        input.expectsMediaDataInRealTime = false
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        guard writer.canAdd(input) else { throw Trouble.writer(nil) }
        writer.add(input)
        guard writer.startWriting() else { throw Trouble.writer(writer.error?.localizedDescription) }
        writer.startSession(atSourceTime: .zero)

        let count = frames(piece, s.fps), land = studio.lands.land, maps = studio.maps, maker = source.maker, look = source.look
        do {
            for i in 0..<count {
                try Task.checkCancellation()
                let t = min(piece.from + Double(i) / Double(s.fps), maker.board.duration)
                // Ask for what's coming, so there's little waiting when it's needed.
                if i % (s.fps / 2) == 0 {
                    var soon: [MapPictures.Key] = [], hills: Set<TileID> = []
                    for ahead in [0.5, 1.0, 1.5, 2.2, 3.0] where t + ahead < piece.to {
                        soon += maker.scene(at: t + ahead).tiles.map { .init(look: look, id: $0.pick.id) }
                        hills.formUnion(maker.landNeeded(at: t + ahead))
                    }
                    let wishes = soon, land = hills
                    await MainActor.run { maps.wish(for: wishes) }
                    Task { try? await studio.lands.load(land) }
                }
                try await hills(maker.landNeeded(at: t), studio)
                let scene = maker.scene(at: t)
                try await maps.load(scene.tiles.map { .init(look: look, id: $0.pick.id) })
                while !input.isReadyForMoreMediaData {
                    guard writer.status == .writing else { throw Trouble.writer(writer.error?.localizedDescription) }
                    try await Task.sleep(for: .milliseconds(4))
                }
                try autoreleasepool {
                    var buffer: CVPixelBuffer?
                    if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
                    guard let buffer else { throw Trouble.writer(writer.error?.localizedDescription) }
                    try renderer.draw(scene, land: land, font: s.font, sticker: source.sticker, into: buffer) { maps.picture(.init(look: look, id: $0)) }
                    guard adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(i), timescale: CMTimeScale(s.fps))) else {
                        throw Trouble.writer(writer.error?.localizedDescription)
                    }
                }
                await step()
            }
        } catch {
            writer.cancelWriting()
            throw error
        }
        input.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: CMTimeScale(s.fps)))
        await writer.finishWriting()
        guard writer.status == .completed else { throw Trouble.writer(writer.error?.localizedDescription) }
    }

    static func saveToPhotos(_ urls: [URL]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Trouble.noAccess }
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
        }
    }
}
