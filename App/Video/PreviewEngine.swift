import Combine
import MapKit
import Metal
import UIKit

/// The picture and the time shown in the preview. Apart from the settings, so the controls aren't redrawn with every frame.
@MainActor
final class Playback: ObservableObject {
    @Published var image: CGImage?
    @Published var time = 0.0
    @Published var playing = false
    /// Some of the map is still on its way.
    @Published var loading = false
    @Published var problem: String?
}

/// Everything needed to draw frames of one version of the video.
struct FrameSource: @unchecked Sendable {
    let maker: FrameMaker
    let look: MapPictures.Look
    let sticker: Sticker?

    /// The person's own image, for either way of drawing.
    struct Sticker {
        let picture: PictureData
        let texture: MTLTexture?
    }

    var settings: VideoSettings { maker.board.settings }
}

/// What the app has to draw with; made once.
final class Studio: @unchecked Sendable {
    let renderer: FrameRenderer
    let maps: MapPictures
    let lands = LandLoader()
    let borders: BorderLines
    let places: PlaceNames
    let countries: CountryMap
    /// Nil when the phone's language is English.
    let local: LocalNames?
    private let localPlaces: PlaceNames

    init() throws {
        renderer = try FrameRenderer()
        maps = MapPictures(device: renderer.device)
        func file(_ name: String, _ type: String) -> Data? {
            Bundle.main.url(forResource: name, withExtension: type).flatMap { try? Data(contentsOf: $0) }
        }
        borders = file("borders", "bin").flatMap { BorderLines($0) } ?? .none
        places = file("places", "tsv").map { PlaceNames($0) } ?? .none
        countries = file("countries", "bin").flatMap { CountryMap($0) } ?? .none
        local = LocalNames(file("names", "tsv") ?? Data(), preferred: Locale.preferredLanguages.first ?? "en")
        localPlaces = local?.places(places, countries) ?? places
    }

    func source(_ board: Storyboard, shortSide: Int, sticker: FrameSource.Sticker?) -> FrameSource {
        let size = board.settings.size(shortSide: shortSide), own = board.settings.localNames ? local : nil
        let maker = FrameMaker(board, land: lands.land, borders: borders, places: own == nil ? places : localPlaces, countries: countries, local: own, width: size.width, height: size.height,
                               measure: OverlayPainter.measure(board.settings.font))
        return FrameSource(maker: maker, look: MapPictures.Look(board.settings), sticker: sticker)
    }
}

/// Draws the preview in the background, one frame at a time, always the latest that was asked for.
@MainActor
final class PreviewEngine {
    let playback = Playback()
    private let studio: Studio
    private let queue = DispatchQueue(label: "preview", qos: .userInteractive)
    private var source: FrameSource?
    private var drawing = false
    private var again = false
    private var frames = 0
    private var landTask: Task<Void, Never>?
    private var landFailed: Date?
    private var ticker: Ticker?
    /// Off while a video is being made: both would want the map service.
    var paused = false { didSet { if paused { pause() } else { draw() } } }

    init(_ studio: Studio) {
        self.studio = studio
        studio.maps.arrived = { [weak self] in self?.draw() }
    }

    func connectionChanged() {
        landFailed = nil
        draw()
    }

    func show(_ s: FrameSource?) {
        source = s
        if let s {
            playback.time = min(playback.time, s.maker.board.duration)
        } else {
            pause()
            playback.image = nil
        }
        draw()
    }

    func seek(_ t: Double) {
        playback.time = min(max(t, 0), source?.maker.board.duration ?? 0)
        draw()
    }

    func play() {
        guard let source, ticker == nil, !paused else { return }
        if playback.time >= source.maker.board.duration - 0.05 { playback.time = 0 }
        playback.playing = true
        ticker = Ticker { [weak self] in self?.advance($0) }
    }

    func pause() {
        ticker?.stop()
        ticker = nil
        if playback.playing { playback.playing = false }
    }

    private func advance(_ seconds: Double) {
        guard let source else { return }
        let end = source.maker.board.duration
        playback.time = min(playback.time + min(seconds, 0.1), end)
        if playback.time >= end { pause() }
        draw()
    }

    private struct Drawn: @unchecked Sendable {
        var image: CGImage?
        var wanted: [MapPictures.Key] = []
        var missing = false
        var land: Set<TileID> = []
        var problem: String?
    }

    private func draw() {
        guard let source, !paused else { return }
        guard !drawing else { again = true; return }
        drawing = true
        frames += 1
        let t = playback.time, ahead = playback.playing && frames % 8 == 0
        queue.async { [studio] in
            let drawn = autoreleasepool { Self.frame(source, studio, t, ahead: ahead) }
            DispatchQueue.main.async { MainActor.assumeIsolated { self.finish(drawn) } }
        }
    }

    private func finish(_ d: Drawn) {
        drawing = false
        if source != nil {
            if let image = d.image { playback.image = image }
            if playback.problem != d.problem { playback.problem = d.problem }
        }
        studio.maps.wish(for: d.wanted)
        fetch(d.land)
        let loading = d.missing || !d.land.isEmpty && landFailed == nil
        if playback.loading != loading { playback.loading = loading }
        if again { again = false; draw() }
    }

    /// Without the heights the land is simply flat, so a failure isn't reported here; exporting does.
    private func fetch(_ ids: Set<TileID>) {
        guard !ids.isEmpty, landTask == nil else { return }
        if let landFailed, Date().timeIntervalSince(landFailed) < 10 { return }
        landTask = Task { [weak self, studio] in
            do {
                try await studio.lands.load(ids)
                self?.landFailed = nil
            } catch { self?.landFailed = Date() }
            self?.landTask = nil
            if self?.landFailed == nil { self?.draw() }
        }
    }

    private nonisolated static func frame(_ source: FrameSource, _ studio: Studio, _ t: Double, ahead: Bool) -> Drawn {
        var out = Drawn()
        let maker = source.maker, look = source.look, land = studio.lands.land
        out.land = maker.landNeeded(at: t).filter { !land.has($0) }
        let scene = maker.scene(at: t)
        var seen: Set<MapPictures.Key> = []
        func want(_ id: TileID) {
            let key = MapPictures.Key(look: look, id: id)
            if seen.insert(key).inserted, !studio.maps.has(key) { out.wanted.append(key) }
        }
        // A rough map first, so there's something to see soon. What's kept on the phone is there soon enough.
        for tile in scene.tiles {
            let key = MapPictures.Key(look: look, id: tile.pick.id)
            if studio.maps.has(key) || studio.maps.isStored(key) { continue }
            want(tile.pick.id.ancestor(max(tile.pick.id.z - 3, TilePicker.minZoom)))
        }
        for tile in scene.tiles { want(tile.pick.id) }
        out.missing = !out.wanted.isEmpty
        if ahead {
            for more in [0.8, 1.6, 2.6] where t + more < maker.board.duration {
                for id in maker.tilesNeeded(at: t + more) { want(id) }
                out.land.formUnion(maker.landNeeded(at: t + more).filter { !land.has($0) })
            }
        }
        do {
            let width = Int(maker.width), height = Int(maker.height)
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, FrameRenderer.bufferKind as CFDictionary, &buffer)
            guard let buffer else { throw FrameRenderer.Trouble.failed }
            try studio.renderer.draw(scene, land: land, font: source.settings.font, sticker: source.sticker?.texture, into: buffer) {
                studio.maps.picture(.init(look: look, id: $0))
            }
            out.image = image(buffer, width, height)
        } catch { out.problem = error.localizedDescription }
        return out
    }

    private nonisolated static func image(_ buffer: CVPixelBuffer, _ width: Int, _ height: Int) -> CGImage? {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8,
                         bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: space,
                         bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)?.makeImage()
    }
}

/// Calls back with every screen refresh, with the seconds since the last one.
@MainActor
private final class Ticker: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval?
    private let tick: (Double) -> Void

    init(_ tick: @escaping (Double) -> Void) {
        self.tick = tick
        super.init()
        let link = CADisplayLink(target: self, selector: #selector(step))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 30)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    @objc private func step(_ link: CADisplayLink) {
        let now = link.timestamp
        if let last { tick(now - last) }
        last = now
    }

    func stop() {
        link?.invalidate()
        link = nil
    }
}
