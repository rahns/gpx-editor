import MapKit
import Metal
import UIKit

/// Pictures of Apple's map, one for each tile, ready for drawing.
final class MapPictures: @unchecked Sendable {
    struct Look: Hashable, Sendable {
        var style: VideoSettings.MapStyle
        var dark: Bool

        init(_ s: VideoSettings) {
            style = s.mapStyle
            // Photos from above look the same at night; only the labels would change.
            dark = s.dark && s.mapStyle != .satellite
        }
    }

    struct Key: Hashable, Sendable {
        let look: Look
        let id: TileID

        /// For the file it's kept in.
        var name: String { "\(look.style.rawValue)\(look.dark ? "-dark" : "")-\(id.z)-\(id.x)-\(id.y)" }
    }

    enum Trouble: LocalizedError {
        case unavailable
        var errorDescription: String? { "The map couldn't be loaded. Check the internet connection and the phone's free storage, then try again." }
    }

    /// Points along a tile's side; pictures are twice that in pixels.
    private static let side = 512.0
    /// Extra map around each tile: Apple's logo and legal text land here and are cut off, and are credited in the video instead.
    private static let margin = 44.0
    private static let atOnce = 4
    private static let most = 84

    private let device: MTLDevice
    private let cache = MapCache.shared
    private let lock = NSLock()
    private var ready: [Key: MTLTexture] = [:]
    private var used: [Key: Int] = [:]
    private var clock = 0
    /// For painting without the graphics chip.
    private var plain: [Key: (picture: PictureData, used: Int)] = [:]

    // Only touched on the main thread.
    private enum Work { case reading(Int), snapshot(MKMapSnapshotter) }
    @MainActor private var running: [Key: Work] = [:]
    @MainActor private var number = 0
    @MainActor private var wishes: [Key] = []
    /// What a video needs, in this order.
    @MainActor private var demands: [Key] = []
    /// Those that only need to be on the phone, not ready for drawing.
    @MainActor private var storing: Set<Key> = []
    @MainActor private var failures: [Key: (count: Int, last: Date)] = [:]
    @MainActor private var gaveUp: [Key: Date] = [:]
    /// The map service only works while the app is on the screen.
    @MainActor var isAway = false { didSet { if !isAway { next() } } }

    /// Called on the main thread when a picture arrives.
    @MainActor var arrived: (() -> Void)?

    init(device: MTLDevice) { self.device = device }

    /// From any thread.
    func picture(_ key: Key) -> MTLTexture? {
        lock.lock()
        defer { lock.unlock() }
        guard let t = ready[key] else { return nil }
        clock += 1
        used[key] = clock
        return t
    }

    func has(_ key: Key) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return ready[key] != nil
    }

    func isStored(_ key: Key) -> Bool { cache.has(key.name) }

    /// The picture as plain bytes, if it's on the phone. Reads the file, so not for the main thread.
    func plainPicture(_ key: Key) -> PictureData? {
        lock.lock()
        clock += 1
        if let p = plain[key]?.picture {
            plain[key]?.used = clock
            lock.unlock()
            return p
        }
        lock.unlock()
        // A damaged file is of no use to anyone.
        guard let p = cache.picture(key.name) else { cache.remove(key.name); return nil }
        lock.lock()
        defer { lock.unlock() }
        plain[key] = (p, clock)
        if plain.count > 60, let old = plain.min(by: { $0.value.used < $1.value.used })?.key { plain[old] = nil }
        return p
    }

    func forgetPlainPictures() {
        lock.lock()
        plain = [:]
        lock.unlock()
    }

    func trim(to count: Int) {
        lock.lock()
        defer { lock.unlock() }
        guard ready.count > count else { return }
        for (key, _) in used.sorted(by: { $0.value < $1.value }).prefix(ready.count - count) {
            ready[key] = nil
            used[key] = nil
        }
    }

    /// What the preview would like next, most important first. Replaces what it asked for before.
    @MainActor func wish(for keys: [Key]) {
        wishes = keys.filter { !has($0) }
        next()
    }

    /// Waits until all of these are ready for drawing, and as long as it takes for downloading to be allowed.
    /// With `patient` off, it returns without those that can't be downloaded now.
    @MainActor func load(_ keys: [Key], patient: Bool = true) async throws {
        // Marks those already here as in use, so they aren't cleared away for the new ones.
        for key in keys { _ = picture(key) }
        try await wait(keys, storing: false, patient: patient) { self.has($0) }
    }

    /// Waits until all of these are on the phone, or until `enough` says to do without the rest. `left` hears how many are still to come.
    @MainActor func store(_ keys: [Key], patient: Bool = true, enough: @MainActor () -> Bool = { false }, left: @MainActor (Int) -> Void = { _ in }) async throws {
        try await wait(keys, storing: true, patient: patient, enough: enough, left: left) { self.isStored($0) }
    }

    /// The picture of this tile or, without it, the sharpest one of more around it.
    func nearest(_ key: Key) -> Key? {
        var z = key.id.z
        while z >= TilePicker.minZoom {
            let k = Key(look: key.look, id: key.id.ancestor(z))
            if has(k) || isStored(k) { return k }
            z -= 1
        }
        return nil
    }

    @MainActor private func wait(_ keys: [Key], storing only: Bool, patient: Bool, enough: @MainActor () -> Bool = { false }, left report: @MainActor (Int) -> Void = { _ in }, until here: (Key) -> Bool) async throws {
        let began = Date()
        defer { drop(keys) }
        while true {
            try Task.checkCancellation()
            let left = keys.filter { !here($0) }
            report(left.count)
            if left.isEmpty || enough() || !patient && Connection.shared.cannotLoad && !left.contains(where: { !only && isStored($0) }) { return }
            if left.contains(where: { gaveUp[$0].map { $0 >= began } ?? false }) { throw Trouble.unavailable }
            for key in left {
                if !demands.contains(key) { demands.append(key) }
                if only { storing.insert(key) } else { storing.remove(key) }
            }
            next()
            try await Task.sleep(for: .milliseconds(only ? 60 : 10))
        }
    }

    @MainActor private func drop(_ keys: [Key]) {
        let gone = Set(keys)
        demands.removeAll { gone.contains($0) }
        storing.subtract(gone)
    }

    /// Stops downloads under way when they aren't allowed any more, or carries on.
    @MainActor func connectionChanged() {
        if Connection.shared.isBlocked {
            for (key, work) in running {
                guard case .snapshot(let s) = work else { continue }
                running[key] = nil
                s.cancel()
            }
        }
        next()
    }

    @MainActor private func next() {
        let cannot = Connection.shared.isBlocked || isAway
        func can(_ key: Key) -> Bool { running[key] == nil && !resting(key) && (!cannot || isStored(key)) }
        while running.count < Self.atOnce {
            if let key = demands.first(where: { can($0) && !(storing.contains($0) ? isStored($0) : has($0)) }) {
                start(key)
            } else if let i = wishes.firstIndex(where: { can($0) && !has($0) }) {
                start(wishes.remove(at: i))
            } else {
                return
            }
        }
    }

    /// Leaves a tile that just failed alone for a while: the map service turns people away when it's asked for a lot at once.
    @MainActor private func resting(_ key: Key) -> Bool {
        failures[key].map { Date().timeIntervalSince($0.last) < Double(min($0.count, 5)) * 2 } ?? false
    }

    @MainActor private func start(_ key: Key) {
        guard isStored(key) else { fetch(key); return }
        number += 1
        let mine = number
        running[key] = .reading(mine)
        DispatchQueue.global(qos: .userInitiated).async { [self] in
            let texture = cache.picture(key.name).flatMap(self.texture)
            DispatchQueue.main.async { MainActor.assumeIsolated {
                guard case .reading(mine)? = self.running[key] else { return }
                self.running[key] = nil
                if texture == nil {
                    // Damaged: without the file, it comes from Apple again.
                    self.cache.remove(key.name)
                    self.next()
                } else { self.finish(key, texture, stored: true) }
            } }
        }
    }

    @MainActor private func fetch(_ key: Key) {
        let t = key.id, extra = t.size * Self.margin / Self.side
        let options = MKMapSnapshotter.Options()
        options.mapRect = MKMapRect(x: t.minX - extra, y: t.minY - extra, width: t.size + 2 * extra, height: t.size + 2 * extra)
        options.size = CGSize(width: Self.side + 2 * Self.margin, height: Self.side + 2 * Self.margin)
        let configuration: MKMapConfiguration = switch key.look.style {
        case .satellite: MKImageryMapConfiguration(elevationStyle: .flat)
        case .hybrid: MKHybridMapConfiguration(elevationStyle: .flat)
        case .standard: MKStandardMapConfiguration(elevationStyle: .flat)
        case .muted: MKStandardMapConfiguration(elevationStyle: .flat, emphasisStyle: .muted)
        }
        // Shops and restaurants would only clutter a video.
        (configuration as? MKStandardMapConfiguration)?.pointOfInterestFilter = .excludingAll
        (configuration as? MKHybridMapConfiguration)?.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = configuration
        options.traitCollection = UITraitCollection(traitsFrom: [
            UITraitCollection(displayScale: 2), UITraitCollection(userInterfaceStyle: key.look.dark ? .dark : .light),
        ])
        let snapshotter = MKMapSnapshotter(options: options)
        running[key] = .snapshot(snapshotter)
        let mine = ObjectIdentifier(snapshotter), onlyStore = storing.contains(key)
        snapshotter.start(with: DispatchQueue.global(qos: .userInitiated)) { [weak self] snapshot, error in
            guard let self else { return }
            var stored = false, texture: MTLTexture?
            if let snapshot, let cut = self.cut(snapshot, t) {
                if let image = cut.makeImage() { stored = self.cache.add(key.name, image) }
                if !(onlyStore && stored), let data = cut.data {
                    texture = self.texture(PictureData(width: cut.width, height: cut.height, bgra: data, bytesPerRow: cut.bytesPerRow))
                }
            }
            let done = stored, made = texture
            DispatchQueue.main.async { MainActor.assumeIsolated {
                // Not if it was stopped meanwhile.
                guard case .snapshot(let now)? = self.running[key], ObjectIdentifier(now) == mine else { return }
                self.running[key] = nil
                self.finish(key, made, stored: done)
            } }
        }
    }

    @MainActor private func finish(_ key: Key, _ texture: MTLTexture?, stored: Bool) {
        if let texture {
            lock.lock()
            clock += 1
            ready[key] = texture
            used[key] = clock
            lock.unlock()
            trim(to: Self.most)
        }
        // A video needs the file; without it (the phone is full) it would be fetched for ever.
        if storing.contains(key) ? stored : texture != nil || stored {
            failures[key] = nil
            gaveUp[key] = nil
            if texture != nil { arrived?() }
        } else if !isAway {
            let count = (failures[key]?.count ?? 0) + 1
            failures[key] = (count, Date())
            if count >= 6, demands.contains(key) {
                failures[key] = nil
                gaveUp[key] = Date()
            }
        }
        next()
    }

    /// Cuts the tile out of the snapshot. Where it ended up is asked from the snapshot itself, as MapKit may shift
    /// or zoom a little to suit itself.
    private func cut(_ snapshot: MKMapSnapshotter.Snapshot, _ t: TileID) -> CGContext? {
        guard let image = snapshot.image.cgImage else { return nil }
        let scale = Double(image.width) / Double(snapshot.image.size.width)
        func place(_ f: Double) -> CGPoint {
            let c = Geo.unproject(t.minX + t.size * f, t.minY + t.size * f)
            return snapshot.point(for: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon))
        }
        // Measured inside the tile: its very edge can be the date line, which has two sides.
        let a = place(0.25), b = place(0.75)
        let wide = Double(b.x - a.x) * 2 * scale, high = Double(b.y - a.y) * 2 * scale
        guard wide > 1, high > 1 else { return nil }
        let left = Double(a.x) * scale - wide / 4, top = Double(a.y) * scale - high / 4

        let n = Int(Self.side * 2)
        guard let context = PictureData.context(n, n) else { return nil }
        context.interpolationQuality = .high
        let sx = Double(n) / wide, sy = Double(n) / high
        // Core Graphics counts from the bottom.
        context.draw(image, in: CGRect(x: -left * sx, y: Double(n) - (Double(image.height) - top) * sy, width: Double(image.width) * sx, height: Double(image.height) * sy))
        return context
    }

    private func texture(_ p: PictureData) -> MTLTexture? { p.texture(device) }
}

extension PictureData {
    /// The smaller copies come along: they keep the distance from shimmering.
    func texture(_ device: MTLDevice) -> MTLTexture? {
        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: true)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        for (i, l) in levels.enumerated() where i < texture.mipmapLevelCount {
            texture.replace(region: MTLRegionMake2D(0, 0, l.width, l.height), mipmapLevel: i, withBytes: l.pixels, bytesPerRow: l.width * 4)
        }
        return texture
    }
}

/// Fetches the heights of the land from the open Terrain Tiles collection.
final class LandLoader: @unchecked Sendable {
    enum Trouble: LocalizedError {
        case unavailable
        var errorDescription: String? { "The 3D landscape couldn't be loaded. Check the internet connection, or turn 3D landscape off." }
    }

    let land = TerrainMap()
    @MainActor private var tasks: [TileID: Task<Void, Error>] = [:]
    @MainActor private var missed: [TileID: Date] = [:]
    @MainActor private var notKept: Set<TileID> = []
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = MapCache.shared.heights
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    @MainActor func load(_ ids: Set<TileID>) async throws {
        let wanted = ids.filter { !land.has($0) }.map { task($0) }
        for t in wanted { try await t.value }
    }

    /// Loads what can be had, and does without the rest: the land is flatter or rougher there.
    func loadWhatThereIs(_ ids: Set<TileID>) async {
        if !ids.allSatisfy(land.has) { await fetchWhatThereIs(ids) }
    }

    @MainActor private func fetchWhatThereIs(_ ids: Set<TileID>) async {
        let now = Date()
        let wanted = ids.filter { id in !land.has(id) && missed[id].map { now.timeIntervalSince($0) > 60 } ?? true }.map { ($0, task($0)) }
        for (id, t) in wanted {
            do { try await t.value; missed[id] = nil } catch { missed[id] = Date() }
        }
    }

    /// Only what's on the phone, so there's never a wait for the network.
    func loadKept(_ ids: Set<TileID>) async {
        if !ids.allSatisfy(land.has) { await fetchKept(ids) }
    }

    @MainActor private func fetchKept(_ ids: Set<TileID>) async {
        for id in ids where !land.has(id) && !notKept.contains(id) {
            if let heights = try? await Self.fetch(id, session, metered: false, tries: 1, kept: true) { land.add(id, heights) } else { notKept.insert(id) }
        }
    }

    /// Gets what it can within this time, and gives up on the rest.
    @MainActor func load(_ ids: Set<TileID>, within seconds: Double) async {
        notKept = []
        await fetchKept(ids)
        let missing = ids.filter { !land.has($0) }
        guard !missing.isEmpty, !Connection.shared.cannotLoad else { return }
        let started = missing.map { task($0) }, end = Date() + seconds
        while Date() < end, !Task.isCancelled, missing.contains(where: { tasks[$0] != nil }) { try? await Task.sleep(for: .milliseconds(50)) }
        for t in started { t.cancel() }
        notKept = []
    }

    @MainActor private func task(_ id: TileID) -> Task<Void, Error> {
        if let t = tasks[id] { return t }
        let metered = Connection.shared.allowsMetered, tries = Connection.shared.cannotLoad ? 1 : 3
        let t = Task { [land, session] in
            defer { tasks[id] = nil }
            let heights = try await Self.fetch(id, session, metered: metered, tries: tries)
            land.add(id, heights)
        }
        tasks[id] = t
        return t
    }

    private static func fetch(_ id: TileID, _ session: URLSession, metered: Bool, tries: Int, kept: Bool = false) async throws -> [Float] {
        guard let url = URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(id.z)/\(id.x)/\(id.y).png") else { throw Trouble.unavailable }
        // Heights that are kept on the phone still come from there.
        var request = URLRequest(url: url, cachePolicy: kept ? .returnCacheDataDontLoad : .returnCacheDataElseLoad, timeoutInterval: 20)
        request.allowsExpensiveNetworkAccess = metered
        request.allowsCellularAccess = metered
        for attempt in 0..<tries {
            if attempt > 0 { try await Task.sleep(for: .seconds(Double(attempt))) }
            guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { continue }
            // Nothing there: sea.
            if http.statusCode == 404 || http.statusCode == 403 { return [Float](repeating: 0, count: TerrainMap.side * TerrainMap.side) }
            if http.statusCode == 200, let heights = TerrainMap.decode(data) { return heights }
        }
        throw Trouble.unavailable
    }
}
