import Metal
import SwiftUI

/// The video being put together: what was chosen, and the preview of it.
@MainActor
final class StudioModel: ObservableObject {
    enum Making: Equatable {
        case no
        case working(VideoExporter.Progress)
        case done([URL])
        case failed(String)
    }

    @Published var settings: VideoSettings { didSet { if settings != oldValue { settingsChanged(oldValue) } } }
    @Published var choices = RouteChoices() { didSet { if choices != oldValue { choicesChanged(oldValue) } } }
    @Published private(set) var route: Route?
    private(set) var journey = Journey.none
    private var journeyRules: Journey.Rules?
    @Published private(set) var board: Storyboard?
    @Published private(set) var making = Making.no
    @Published private(set) var sticker: UIImage?
    @Published var message: String?
    /// The graphics can't be used at all; nothing works then.
    let broken: String?

    let playback: Playback
    private let studio: Studio?
    private let engine: PreviewEngine?
    private var document: GPXDocument?
    private var fileName = ""
    private(set) var building = false
    private var stale = false
    private var routeStale = false
    private var saveTask: Task<Void, Never>?
    private var makeTask: Task<Void, Never>?
    private var ownImage: FrameSource.Sticker?

    private static let settingsKey = "videoSettings", choicesKey = "videoChoices"
    private static var stickerFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("marker.png")
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey) {
            settings = VideoSettings.decode(data)
        } else {
            var s = VideoSettings()
            VideoPreset.trip.apply(to: &s)
            s.miles = Locale.current.measurementSystem != .metric
            settings = s
        }
        do {
            let studio = try Studio()
            self.studio = studio
            let engine = PreviewEngine(studio)
            self.engine = engine
            playback = engine.playback
            broken = nil
            Connection.shared.changed = { [weak engine] in
                studio.maps.connectionChanged()
                engine?.connectionChanged()
            }
            BackgroundWork.shared.changed = { [weak engine] away in
                studio.maps.isAway = away
                // Either way of drawing has its own pictures; both at once is a lot of memory.
                if away { studio.maps.trim(to: 0) } else {
                    studio.maps.forgetPlainPictures()
                    engine?.connectionChanged()
                }
            }
        } catch {
            studio = nil
            engine = nil
            playback = Playback()
            broken = error.localizedDescription
        }
        if let data = try? Data(contentsOf: Self.stickerFile), let image = UIImage(data: data) { use(image) }
    }

    // MARK: The route

    /// Called for every new file and after every edit.
    func update(_ d: GPXDocument?, file: String) {
        document = d
        guard let d else {
            route = nil
            board = nil
            engine?.show(nil)
            return
        }
        if file != fileName {
            fileName = file
            // Not the last trip while the new one is worked out.
            route = nil
            board = nil
            engine?.show(nil)
            let saved = UserDefaults.standard.data(forKey: Self.choicesKey).flatMap { try? JSONDecoder().decode(RouteChoices.Saved.self, from: $0) }
            if let saved, saved.file == file {
                choices = RouteChoices(saved, d)
            } else {
                choices = RouteChoices()
                if let r = Route(d) {
                    var s = settings
                    s.suit(r)
                    if s.title.isEmpty { s.title = (file as NSString).deletingPathExtension }
                    settings = s
                }
                engine?.seek(0)
                save()
            }
        }
        routeStale = true
        rebuild()
    }

    /// Every country that isn't on the route yet, by name.
    var otherCountries: [CountryMap.Country] {
        let there = Set(journey.visits.map(\.name))
        return (studio?.countries.countries ?? []).filter { !there.contains($0.name) }.sorted { $0.name < $1.name }
    }

    /// Settings can change faster than a storyboard is made; the last one always gets made.
    private func rebuild() {
        stale = true
        guard !building, let document else { return }
        building = true
        stale = false
        let s = settings, c = choices, old = routeStale ? nil : route, known = journey, knownRules = journeyRules, map = studio?.countries ?? .none
        routeStale = false
        Task {
            let (route, journey, rules, board) = await Task.detached(priority: .userInitiated) { () -> (Route?, Journey, Journey.Rules?, Storyboard?) in
                guard let r = old ?? Route(document, c) else { return (nil, .none, nil, nil) }
                let rules = Journey.Rules(r, c, s)
                let j = old == nil || rules != knownRules ? Journey(r, map, rules) : known
                return (r, j, rules, Storyboard(r, c, s, j))
            }.value
            building = false
            if old == nil { self.route = route }
            self.journey = journey
            journeyRules = rules
            self.board = board
            engine?.show(board.flatMap { source($0, shortSide: 540) })
            if stale { rebuild() }
        }
    }

    private func source(_ board: Storyboard, shortSide: Int) -> FrameSource? {
        studio?.source(board, shortSide: shortSide, sticker: board.settings.marker == .image ? ownImage : nil)
    }

    private func settingsChanged(_ old: VideoSettings) {
        rebuild()
        save()
    }

    private func choicesChanged(_ old: RouteChoices) {
        if choices.hiddenLists != old.hiddenLists || choices.from != old.from || choices.to != old.to { routeStale = true }
        rebuild()
        save()
    }

    private func save() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(0.6))
            if !Task.isCancelled { self?.saveNow() }
        }
    }

    func saveNow() {
        saveTask?.cancel()
        if let data = try? JSONEncoder().encode(settings) { UserDefaults.standard.set(data, forKey: Self.settingsKey) }
        if let document, let data = try? JSONEncoder().encode(choices.saved(document, file: fileName)) { UserDefaults.standard.set(data, forKey: Self.choicesKey) }
    }

    /// The lines in the file that can be travelled.
    var tracks: [(index: Int, title: String)] {
        guard let document else { return [] }
        return Route.usableLists(document).map { ($0, document.lists[$0].title) }
    }

    // MARK: Choices for one stretch or stop

    func leg(_ id: UInt32) -> Binding<RouteChoices.Leg> {
        Binding(get: { self.choices.legs[id] ?? .init() }, set: { self.choices.legs[id] = $0 == .init() ? nil : $0 })
    }

    func mark(_ id: UInt32) -> Binding<RouteChoices.StopMark?> {
        Binding(get: { self.choices.marks[id] }, set: { self.choices.marks[id] = $0 })
    }

    // MARK: Watching

    func togglePlay() { if playback.playing { engine?.pause() } else { engine?.play() } }
    func pause() { engine?.pause() }
    func seek(_ t: Double) { engine?.pause(); engine?.seek(t) }

    func showLeg(_ i: Int) {
        guard let board, board.legStarts.indices.contains(i), board.legTimes.indices.contains(i) else { return }
        seek(board.legStarts[i] + board.legTimes[i] / 2)
    }

    /// Frees map pictures when the phone runs short of memory.
    func freeMemory() {
        studio?.maps.trim(to: 30)
        studio?.maps.forgetPlainPictures()
    }

    // MARK: The person's own image

    func setSticker(_ data: Data?) {
        guard let data, let image = UIImage(data: data) else { message = "That image couldn't be opened."; return }
        let size = CGSize(width: image.size.width * image.scale, height: image.size.height * image.scale)
        guard size.width > 0, size.height > 0 else { return }
        let part = min(1, 1024 / max(size.width, size.height))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        // Drawn afresh: smaller, the right way up, and with its see-through parts kept.
        let target = CGSize(width: max(1, (size.width * part).rounded()), height: max(1, (size.height * part).rounded()))
        let small = UIGraphicsImageRenderer(size: target, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: target)) }
        do {
            try FileManager.default.createDirectory(at: Self.stickerFile.deletingLastPathComponent(), withIntermediateDirectories: true)
            try small.pngData()?.write(to: Self.stickerFile, options: .atomic)
        } catch { message = "The image couldn't be kept. \(error.localizedDescription)" }
        use(small)
        var s = settings
        s.marker = .image
        s.imageAspect = target.width / target.height
        s.imageVersion += 1
        settings = s
    }

    private func use(_ image: UIImage) {
        guard let cg = image.cgImage else { return }
        sticker = image
        ownImage = PictureData(cg).map { p in FrameSource.Sticker(picture: p, texture: studio.flatMap { p.texture($0.renderer.device) }) }
    }

    // MARK: Making the video

    /// `inClips` makes a file for each stretch between two stops.
    func make(inClips: Bool) {
        guard making == .no || isFinished, let studio, let route, let engine else { return }
        saveNow()
        engine.paused = true
        making = .working(.init())
        Connection.shared.startExport()
        UIApplication.shared.isIdleTimerDisabled = true
        let s = settings, c = choices, j = journey, name = s.title.isEmpty ? (fileName as NSString).deletingPathExtension : s.title
        BackgroundWork.shared.begin(name.isEmpty ? "GPX to Reel" : name)
        makeTask = Task {
            do {
                // From the settings as they are now, even if the preview is a step behind.
                let board = await Task.detached { Storyboard(route, c, s, j) }.value
                guard let source = source(board, shortSide: s.resolution) else { throw FrameRenderer.Trouble.noGraphics }
                let pieces = inClips ? board.clips.map { VideoExporter.Piece(title: $0.title, from: $0.from, to: $0.to) }
                    : [VideoExporter.Piece(title: name, from: 0, to: board.duration)]
                let urls = try await VideoExporter.make(source, studio, pieces, name: name) { [weak self] p in
                    guard case .working = self?.making else { return }
                    self?.making = .working(p)
                    BackgroundWork.shared.report(p.part, step: p.step, p.text, waiting: p.waits)
                }
                making = .done(urls)
                BackgroundWork.shared.end(urls.count == 1 ? "Your video is ready" : "Your \(urls.count) clips are ready")
            } catch {
                making = error is CancellationError || Task.isCancelled ? .no : .failed(error.localizedDescription)
                BackgroundWork.shared.end(nil)
            }
            UIApplication.shared.isIdleTimerDisabled = false
            Connection.shared.endExport()
            engine.paused = false
        }
    }

    private var isFinished: Bool {
        switch making {
        case .done, .failed: true
        case .no, .working: false
        }
    }

    func stopMaking() { makeTask?.cancel() }
    func finishMaking() { if isFinished { making = .no } }
}
