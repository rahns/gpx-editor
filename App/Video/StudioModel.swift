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
    /// Everything that undo goes back to.
    struct Work: Equatable {
        var settings: VideoSettings
        var choices: RouteChoices
        var look: VideoSettings?
    }
    @Published private(set) var history = History<Work>()
    /// The settings as the last look left them, to tell what was changed by hand since.
    private(set) var look: VideoSettings?
    /// The file has no elevations and the heights of the land along the route couldn't be loaded.
    @Published private(set) var heightsMissing = false
    /// The preview fills the screen, so it's worth drawing sharper.
    var isFull = false { didSet { if isFull != oldValue { showBoard() } } }
    /// Called when someone changes something.
    var edited: (() -> Void)?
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
    /// Metres above sea level along the route, for its profile.
    private var heights: [Double]?
    private var heightTask: Task<Void, Never>?
    /// Goes up with every other route.
    private var routeNumber = 0
    /// Goes up when another file is opened, so what's still being worked out for the last one is dropped.
    private var fileNumber = 0
    /// Changes made by the app itself aren't something to undo.
    private var quietly = false
    /// Started without a route: the video's length and pauses go on fitting it as it grows, until something is changed by hand.
    private var growing = false

    private static let settingsKey = "videoSettings", choicesKey = "videoChoices", lookKey = "videoLook"
    private static var stickerFile: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("marker.png")
    }

    init() {
        if let data = UserDefaults.standard.data(forKey: Self.settingsKey) {
            settings = VideoSettings.decode(data)
            look = UserDefaults.standard.data(forKey: Self.lookKey).map(VideoSettings.decode)
        } else {
            let s = Self.fresh
            settings = s
            look = s
        }
        do {
            let studio = try Studio()
            self.studio = studio
            let engine = PreviewEngine(studio)
            self.engine = engine
            playback = engine.playback
            broken = nil
            Connection.shared.changed = { [weak engine, weak self] in
                studio.maps.connectionChanged()
                engine?.connectionChanged()
                self?.loadExtras()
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
        loadExtras()
    }

    /// How everything is set in a new project.
    private static var fresh: VideoSettings {
        var s = VideoSettings()
        VideoPreset.trip.apply(to: &s)
        s.miles = Locale.current.measurementSystem != .metric
        return s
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
            fileNumber += 1
            // Not the last trip while the new one is worked out.
            route = nil
            board = nil
            engine?.show(nil)
            let saved = UserDefaults.standard.data(forKey: Self.choicesKey).flatMap { try? JSONDecoder().decode(RouteChoices.Saved.self, from: $0) }
            quietly = true
            if let saved, saved.file == file {
                choices = RouteChoices(saved, d)
            } else {
                choices = RouteChoices()
                settings = suited(settings, d)
                engine?.seek(0)
                save()
            }
            quietly = false
            history = .init()
            growing = Route(d) == nil
        } else if growing, let r = Route(d) {
            if history.canUndo || history.canRedo { growing = false } else {
                var s = settings
                s.suit(r)
                // Only a title someone typed.
                s.title = settings.title
                quietly = true
                if s != settings { settings = s }
                quietly = false
            }
        }
        routeStale = true
        rebuild()
    }

    private func suited(_ settings: VideoSettings, _ d: GPXDocument) -> VideoSettings {
        guard let r = Route(d) else { return settings }
        var s = settings
        s.suit(r)
        if s.title.isEmpty { s.title = (fileName as NSString).deletingPathExtension }
        return s
    }

    // MARK: Projects

    /// Lets go of the file, and of what was chosen for its stretches and points. With `settings`, of everything else too.
    func clear(settings all: Bool) {
        saveTask?.cancel()
        fileNumber += 1
        document = nil
        growing = false
        fileName = ""
        route = nil
        board = nil
        journey = .none
        engine?.show(nil)
        engine?.seek(0)
        quietly = true
        choices = RouteChoices()
        if all { settings = keepingImage(Self.fresh); look = settings } else { settings.title = "" }
        quietly = false
        saveTask?.cancel()
        history = .init()
        UserDefaults.standard.removeObject(forKey: Self.choicesKey)
        saveNow()
    }

    func open(_ p: Project, _ d: GPXDocument) {
        clear(settings: true)
        document = d
        fileName = p.file
        quietly = true
        if let image = p.image {
            // The picture that belongs to these settings, without changing them.
            setSticker(image)
        }
        settings = keepingImage(p.settings)
        look = p.look
        choices = RouteChoices(p.choices, d)
        quietly = false
        growing = Route(d) == nil
        history = .init()
        saveNow()
        routeStale = true
        rebuild()
    }

    /// The video's part of a project file.
    func pack(_ gpx: Data, estimated: [[Int]], file: String) -> Project {
        Project(file: file, gpx: gpx, estimated: estimated, settings: settings, look: look, choices: choices.saved(document, file: file),
                image: settings.marker == .image ? try? Data(contentsOf: Self.stickerFile) : nil)
    }

    /// Everything as in a new project, for the same route.
    func resetAll() {
        let s = keepingImage(document.map { suited(Self.fresh, $0) } ?? Self.fresh)
        // The look last, so that undoing brings back the one before.
        settings = s
        look = s
        choices = RouteChoices()
    }

    // MARK: Looks

    func apply(_ p: VideoPreset) {
        var s = settings
        p.apply(to: &s)
        settings = s
        look = s
        save()
    }

    // MARK: Undo

    func undo() { if let w = history.undo(.init(settings: settings, choices: choices, look: look)) { restore(w) } }
    func redo() { if let w = history.redo(.init(settings: settings, choices: choices, look: look)) { restore(w) } }

    private func restore(_ w: Work) {
        quietly = true
        settings = keepingImage(w.settings)
        choices = w.choices
        look = w.look
        quietly = false
        edited?()
    }

    /// There's only ever one image on the phone, whatever else is changed.
    private func keepingImage(_ s: VideoSettings) -> VideoSettings {
        var s = s
        s.imageAspect = settings.imageAspect
        s.imageVersion = settings.imageVersion
        return s
    }

    private func note(_ old: Work) {
        guard !quietly else { return }
        history.changed(from: old, at: ProcessInfo.processInfo.systemUptime)
        edited?()
    }

    // MARK: What the route needs besides the map

    /// The Maps logo, and the heights for a profile the file has none for.
    private func loadExtras() {
        guard let studio else { return }
        MapsLogo.prepare { [weak self] in self?.showBoard() }
        guard settings.showProfile, let route, !route.hasElevations, heights == nil, heightTask == nil else { return }
        let number = routeNumber
        heightTask = Task {
            let places = Storyboard.heightPlaces(route), need = Storyboard.heightTiles(places)
            await studio.lands.loadWhatThereIs(need.tiles)
            heightTask = nil
            guard number == routeNumber else { loadExtras(); return }
            heightsMissing = !need.tiles.allSatisfy { studio.lands.land.has($0) }
            guard !heightsMissing else { return }
            heights = studio.lands.land.heights(places, z: need.zoom)
            rebuild()
        }
    }

    /// As it's written on the video.
    func countryName(_ name: String, _ code: String) -> String {
        settings.localNames ? studio?.local?.country(name, code: code) ?? name : name
    }

    /// Names can be in another language than English.
    var hasLocalNames: Bool { studio?.local != nil }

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
        let s = settings, c = choices, old = routeStale ? nil : route, known = journey, knownRules = journeyRules, heights = routeStale ? nil : heights, map = studio?.countries ?? .none
        let number = fileNumber
        routeStale = false
        Task {
            let (route, journey, rules, board) = await Task.detached(priority: .userInitiated) { () -> (Route?, Journey, Journey.Rules?, Storyboard?) in
                guard let r = old ?? Route(document, c) else { return (nil, .none, nil, nil) }
                let rules = Journey.Rules(r, c, s)
                let j = old == nil || rules != knownRules ? Journey(r, map, rules) : known
                return (r, j, rules, Storyboard(r, c, s, j, heights: heights))
            }.value
            building = false
            guard number == fileNumber else { routeStale = true; rebuild(); return }
            if old == nil {
                self.route = route
                routeNumber += 1
                self.heights = nil
            }
            self.journey = journey
            journeyRules = rules
            self.board = board
            showBoard()
            if stale { rebuild() } else { loadExtras() }
        }
    }

    private func showBoard() { engine?.show(board.flatMap { source($0, shortSide: isFull ? 1080 : 540) }) }

    private func source(_ board: Storyboard, shortSide: Int) -> FrameSource? {
        studio?.source(board, shortSide: shortSide, sticker: board.settings.marker == .image ? ownImage : nil)
    }

    private func settingsChanged(_ old: VideoSettings) {
        note(.init(settings: old, choices: choices, look: look))
        rebuild()
        save()
    }

    private func choicesChanged(_ old: RouteChoices) {
        note(.init(settings: settings, choices: old, look: look))
        if choices.hiddenLists != old.hiddenLists || choices.from != old.from || choices.to != old.to || choices.names != old.names { routeStale = true }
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
        if let look, let data = try? JSONEncoder().encode(look) { UserDefaults.standard.set(data, forKey: Self.lookKey) }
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

    /// Gives a point a name in the video. An empty one, or the file's own, takes it back.
    func rename(_ p: RoutePoint, _ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        choices.names[p.id] = name.isEmpty || name == p.fileName ? nil : name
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
        studio?.renderer.forget()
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
    /// `mobileData` says whether it may be used, should the phone be on it.
    func make(inClips: Bool, mobileData: Bool) {
        guard making == .no || isFinished, let studio, let route, let engine else { return }
        saveNow()
        engine.paused = true
        making = .working(.init())
        Connection.shared.startExport(mobileData: mobileData)
        UIApplication.shared.isIdleTimerDisabled = true
        let s = settings, c = choices, j = journey, h = heights, name = s.title.isEmpty ? (fileName as NSString).deletingPathExtension : s.title
        BackgroundWork.shared.begin(name.isEmpty ? "GPX to Reel" : name)
        makeTask = Task {
            do {
                // From the settings as they are now, even if the preview is a step behind.
                let board = await Task.detached { Storyboard(route, c, s, j, heights: h) }.value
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
