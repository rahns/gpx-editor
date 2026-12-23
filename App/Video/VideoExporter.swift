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

    struct Progress: Equatable, Sendable {
        enum Stage: Sendable { case loading, drawing }
        var stage = Stage.loading
        /// 0…1 of this stage.
        var step = 0.0
        /// 0…1 over everything.
        var part: Double { stage == .loading ? loadingShare * step : loadingShare + (1 - loadingShare) * step }
        var number: String { stage == .loading ? "Step 1/2" : "Step 2/2" }
        /// Nothing happens until the app is opened.
        var waits = false
        /// Bytes of map loaded for this video, and about how many it will be. 0 if it's all on the phone already.
        var loaded = 0
        var expected = 0

        /// Like "0.2 / 1.3 GB".
        var size: String? {
            guard expected > 0 else { return nil }
            let big = expected >= 1_000_000_000, unit = big ? 1e9 : 1e6
            func number(_ bytes: Int) -> String { (Double(bytes) / unit).formatted(.number.precision(.fractionLength(big ? 1 : 0))) }
            return "\(number(loaded)) / \(number(expected)) \(big ? "GB" : "MB")"
        }

        var text: String {
            if waits { return "Open GPX to Reel to carry on" }
            return "\(number): " + (stage == .loading ? "Loading the map" : "Drawing the video")
        }
    }

    /// How much of the progress is for loading the map.
    private static let loadingShare = 0.35

    /// First gets the whole map, as that only works while the app is on the screen, then draws.
    static func make(_ source: FrameSource, _ studio: Studio, _ pieces: [Piece], name: String,
                     progress: @escaping @MainActor @Sendable (Progress) -> Void) async throws -> [URL] {
        // Its own renderers: the preview has another size.
        let first = try FrameRenderer()
        let brushes = (0..<min(max(ProcessInfo.processInfo.activeProcessorCount - 2, 2), 4)).map { Brush($0 == 0 ? first : FrameRenderer(like: first)) }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Videos", isDirectory: true)
        // Earlier videos were saved or shared, or weren't wanted.
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        MapCache.shared.hold(true)
        defer {
            MapCache.shared.hold(false)
            studio.maps.forgetPlainPictures()
        }
        let fps = source.settings.fps, total = pieces.reduce(0) { $0 + frames($1, fps) }
        var urls: [URL] = []
        do {
            try await loadMaps(source, studio, pieces, total, progress)
            var before = 0
            for (i, piece) in pieces.enumerated() {
                let title = pieces.count == 1 ? name : String(format: "%02d ", i + 1) + piece.title
                let url = folder.appendingPathComponent(clean(title) + ".mp4")
                let sofar = before
                var attempt = 0
                while true {
                    attempt += 1
                    let trips = await MainActor.run { BackgroundWork.shared.trips }
                    do {
                        try await write(piece, to: url, source, studio, brushes) { frame, waits in
                            // Rarely enough not to slow it down on the screen; every frame where iOS watches for progress.
                            let every = await BackgroundWork.shared.isAway ? 1 : 3
                            if frame % every == 0 || waits {
                                await progress(Progress(stage: .drawing, step: Double(sofar + frame) / Double(total), waits: waits))
                            }
                        }
                        break
                    } catch let error as Trouble {
                        // iOS can stop the video encoder when an app is left. The file is lost then, but the map isn't.
                        guard attempt < 4, await MainActor.run(body: { BackgroundWork.shared.trips != trips || BackgroundWork.shared.isAway }) else { throw error }
                        if attempt > 1 { try await comeBack("The video encoder was stopped (\(error.localizedDescription))", Progress(stage: .drawing, step: Double(before) / Double(total), waits: true), progress) }
                        try? FileManager.default.removeItem(at: url)
                    }
                }
                before += frames(piece, fps)
                urls.append(url)
            }
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        return urls
    }

    private static func loadMaps(_ source: FrameSource, _ studio: Studio, _ pieces: [Piece], _ total: Int, _ progress: @escaping @MainActor @Sendable (Progress) -> Void) async throws {
        let fps = source.settings.fps, maker = source.maker, maps = studio.maps
        var done = 0, seen: Set<TileID> = []
        // Counted beforehand at a few moments per second, which finds nearly all of them.
        var missing: Set<TileID> = []
        for piece in pieces {
            for i in stride(from: 0, to: frames(piece, fps), by: max(fps / 6, 1)) {
                try Task.checkCancellation()
                for id in maker.tilesNeeded(at: time(i, piece, maker, fps)) { missing.formUnion([id, spare(id)]) }
            }
        }
        let count = missing.filter { !maps.isStored(.init(look: source.look, id: $0)) }.count, before = MapCache.shared.added
        var got = 0
        /// iOS doesn't say how much it downloads, so this goes by the size of the pictures so far. The first few say little.
        /// The percentage goes by the pictures too or, with all of them on the phone, by how much of the video was looked through.
        @Sendable func now(_ seen: Double, _ got: Int, _ left: Int, waits: Bool = false) -> Progress {
            let loaded = MapCache.shared.added - before, total = max(count, got + left)
            let each = Double(loaded + 10 * 400_000) / Double(got + 10)
            return Progress(step: total == 0 ? seen : Double(got) / Double(total), waits: waits, loaded: loaded, expected: total == 0 ? 0 : loaded + Int(each * Double(total - got)))
        }
        for piece in pieces {
            let count = frames(piece, fps)
            // A second at a time: which pictures are needed depends a little on the hills.
            for from in stride(from: 0, to: count, by: fps) {
                try Task.checkCancellation()
                let times = (from..<min(from + fps, count)).map { time($0, piece, maker, fps) }
                let part = Double(done) / Double(total)
                await progress(now(part, got, 0))
                try await hills(times.reduce(into: Set<TileID>()) { $0.formUnion(maker.landNeeded(at: $1)) }, studio) { await progress(now(part, got, 0, waits: $0)) }
                var wanted: [MapPictures.Key] = []
                for t in times {
                    for id in maker.tilesNeeded(at: t) {
                        for id in [id, spare(id)] where seen.insert(id).inserted { wanted.append(.init(look: source.look, id: id)) }
                    }
                }
                let keys = wanted.filter { !maps.isStored($0) }
                if !keys.isEmpty {
                    if await MainActor.run(body: { BackgroundWork.shared.isAway }) { try await comeBack("Part of the map still had to be loaded.", now(part, got, keys.count, waits: true), progress) }
                    let sofar = got
                    var last = -1
                    try await maps.store(keys) { left in
                        guard left != last else { return }
                        last = left
                        progress(now(part, sofar + keys.count - left, left))
                    }
                    got += keys.count
                }
                done += times.count
            }
        }
        await progress(Progress(step: 1))
    }

    /// A rougher picture of the same place and more around it: the view can turn out a little different when it's drawn, and
    /// nothing new can be loaded in the background.
    private static func spare(_ id: TileID) -> TileID { id.ancestor(max(id.z - 2, TilePicker.minZoom)) }

    private static func time(_ frame: Int, _ piece: Piece, _ maker: FrameMaker, _ fps: Int) -> Double {
        min(piece.from + Double(frame) / Double(fps), maker.board.duration)
    }

    private static func comeBack(_ why: String, _ now: Progress, _ progress: @escaping @MainActor @Sendable (Progress) -> Void) async throws {
        if await MainActor.run(body: { BackgroundWork.shared.isAway }) { await progress(now) }
        try await BackgroundWork.shared.waitUntilOpen(why)
    }

    private static func frames(_ p: Piece, _ fps: Int) -> Int { max(1, Int(((p.to - p.from) * Double(fps)).rounded())) }

    private static func clean(_ name: String) -> String {
        let bad = CharacterSet(charactersIn: "/\\:?%*|\"<>").union(.controlCharacters).union(.newlines)
        let s = name.components(separatedBy: bad).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return s.isEmpty ? "Reel" : String(s.prefix(80))
    }

    /// Waits while downloading isn't allowed or doesn't work from the background, instead of giving up.
    @MainActor private static func hills(_ ids: Set<TileID>, _ studio: Studio, _ waiting: (Bool) async -> Void) async throws {
        while true {
            let away = BackgroundWork.shared.isAway
            do { return try await studio.lands.load(ids) } catch {
                try Task.checkCancellation()
                guard Connection.shared.isBlocked || away else { throw error }
                if BackgroundWork.shared.isAway {
                    await waiting(true)
                    try await BackgroundWork.shared.waitUntilOpen("The 3D landscape couldn't be loaded.")
                    await waiting(false)
                }
                try await Connection.shared.waitUntilAllowed()
            }
        }
    }

    private static func write(_ piece: Piece, to url: URL, _ source: FrameSource, _ studio: Studio, _ brushes: [Brush],
                              _ step: @escaping @Sendable (Int, Bool) async -> Void) async throws {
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

        let count = frames(piece, s.fps), fps = s.fps
        do {
            // Several frames are worked on at once. A brush is free again by the time its next frame starts.
            try await withThrowingTaskGroup(of: Int.self) { group in
                var next = 0, written = 0, ready: Set<Int> = [], buffers: [Int: Canvas] = [:]
                func start() throws {
                    guard next < count else { return }
                    var buffer: CVPixelBuffer?
                    if let pool = adaptor.pixelBufferPool { CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer) }
                    guard let buffer else { throw Trouble.writer(writer.error?.localizedDescription) }
                    let i = next, canvas = Canvas(buffer: buffer), brush = brushes[i % brushes.count]
                    buffers[i] = canvas
                    next += 1
                    group.addTask {
                        try await paint(i, piece, source, studio, brush, canvas, step)
                        return i
                    }
                }
                for _ in brushes { try start() }
                while let i = try await group.next() {
                    ready.insert(i)
                    while ready.remove(written) != nil, let canvas = buffers.removeValue(forKey: written) {
                        while !input.isReadyForMoreMediaData {
                            guard writer.status == .writing else { throw Trouble.writer(writer.error?.localizedDescription) }
                            try await Task.sleep(for: .milliseconds(4))
                        }
                        guard adaptor.append(canvas.buffer, withPresentationTime: CMTime(value: CMTimeValue(written), timescale: CMTimeScale(fps))) else {
                            throw Trouble.writer(writer.error?.localizedDescription)
                        }
                        written += 1
                        await step(written, !BackgroundWork.shared.mayWork)
                        try start()
                    }
                }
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

    private struct Canvas: @unchecked Sendable { let buffer: CVPixelBuffer }

    /// What one frame at a time is drawn with.
    private final class Brush: @unchecked Sendable {
        let renderer: FrameRenderer
        var soft: SoftRenderer?
        init(_ r: FrameRenderer) { renderer = r }
    }

    private static func paint(_ i: Int, _ piece: Piece, _ source: FrameSource, _ studio: Studio, _ brush: Brush, _ canvas: Canvas,
                              _ step: @escaping @Sendable (Int, Bool) async -> Void) async throws {
        let s = source.settings, land = studio.lands.land, maps = studio.maps, maker = source.maker, look = source.look, buffer = canvas.buffer
        let t = time(i, piece, maker, s.fps)
        // Get ready what's coming, so there's little waiting when it's needed. Not more than fits, or it pushes out what's in use.
        if i % (s.fps / 2) == 0 {
            let ahead = [0.3, 0.6, 1.0, 1.5].map { t + $0 }.filter { $0 < piece.to }
            var seen: Set<TileID> = []
            let wishes = ahead.flatMap { maker.tilesNeeded(at: $0) }.filter { seen.insert($0).inserted }.prefix(40).map { MapPictures.Key(look: look, id: $0) }
            let hills = ahead.reduce(into: Set<TileID>()) { $0.formUnion(maker.landNeeded(at: $1)) }
            await MainActor.run { maps.wish(for: BackgroundWork.shared.isAway ? [] : wishes) }
            Task { try? await studio.lands.load(hills) }
        }
        try await hills(maker.landNeeded(at: t), studio) { await step(i, $0) }
        let scene = maker.scene(at: t), keys = scene.tiles.map { MapPictures.Key(look: look, id: $0.pick.id) }, needed = Set(keys).count

        var refused = 0
        while true {
            try Task.checkCancellation()
            // The graphics chip while the app is on the screen, the processor when it isn't.
            let (away, mayWork) = await MainActor.run { (BackgroundWork.shared.isAway, BackgroundWork.shared.mayWork) }
            if !away, refused < 2 {
                brush.soft = nil
                try await maps.load(keys)
                // All in hand before drawing: they're let go of the moment the app is left.
                let ready = Dictionary(keys.compactMap { k in maps.picture(k).map { (k.id, $0) } }) { a, _ in a }
                guard ready.count == needed else { continue }
                if (try? autoreleasepool { try brush.renderer.draw(scene, land: land, font: s.font, sticker: source.sticker?.texture, into: buffer) { ready[$0] } }) != nil { return }
                refused += 1
            } else if mayWork {
                var ready: [TileID: PictureData] = [:], whole = true
                for key in keys where ready[key.id] == nil {
                    var id = key.id, found = maps.plainPicture(key)
                    while found == nil, id.z > TilePicker.minZoom {
                        id = id.ancestor(id.z - 1)
                        found = ready[id] ?? maps.plainPicture(.init(look: look, id: id))
                    }
                    if let found { ready[id] = found } else { whole = false }
                }
                if whole {
                    let painter = brush.soft ?? SoftRenderer(width: Int(maker.width), height: Int(maker.height))
                    brush.soft = painter
                    try autoreleasepool { try FrameRenderer.draw(scene, with: painter, land: land, font: s.font, sticker: source.sticker?.picture, into: buffer) { ready[$0] } }
                    return
                }
                // iOS cleared some of the map away: it has to be fetched again, on the screen.
                if !away { try await maps.store(keys); continue }
                await step(i, true)
                try await BackgroundWork.shared.waitUntilOpen("Part of the map was no longer on the phone.")
            } else {
                await step(i, true)
                try await BackgroundWork.shared.waitUntilOpen()
            }
        }
    }

    static func saveToPhotos(_ urls: [URL]) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else { throw Trouble.noAccess }
        try await PHPhotoLibrary.shared().performChanges {
            for url in urls { PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: url) }
        }
    }
}
