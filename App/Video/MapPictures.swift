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
    }

    enum Trouble: LocalizedError {
        case unavailable, paused
        var errorDescription: String? { "The map couldn't be loaded. Check the internet connection and try again." }
    }

    /// Points along a tile's side; pictures are twice that in pixels.
    private static let side = 512.0
    /// Extra map around each tile: Apple's logo and legal text land here and are cut off, and are credited in the video instead.
    private static let margin = 44.0
    private static let atOnce = 4
    private static let most = 84

    private let device: MTLDevice
    private let commands: MTLCommandQueue?
    private let lock = NSLock()
    private var ready: [Key: MTLTexture] = [:]
    private var used: [Key: Int] = [:]
    private var clock = 0

    // Only touched on the main thread.
    @MainActor private var running: [Key: MKMapSnapshotter] = [:]
    @MainActor private var wishes: [Key] = []
    @MainActor private var demands: [Key: [CheckedContinuation<Void, Error>]] = [:]
    @MainActor private var order: [Key] = []
    @MainActor private var failures: [Key: (count: Int, last: Date)] = [:]

    /// Called on the main thread when a picture arrives.
    @MainActor var arrived: (() -> Void)?

    init(device: MTLDevice) {
        self.device = device
        commands = device.makeCommandQueue()
    }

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

    /// Waits until all of these are there, and as long as it takes for downloading to be allowed.
    @MainActor func load(_ keys: [Key]) async throws {
        while true {
            if keys.contains(where: { !has($0) }) { try await Connection.shared.waitUntilAllowed() }
            do { return try await loadNow(keys) } catch Trouble.paused { continue }
        }
    }

    /// Stops everything under way when downloading isn't allowed any more, or carries on.
    @MainActor func connectionChanged() {
        guard Connection.shared.isBlocked else { next(); return }
        let stopped = running.values
        running = [:]
        stopped.forEach { $0.cancel() }
        order = []
        let waiting = demands.values.flatMap { $0 }
        demands = [:]
        waiting.forEach { $0.resume(throwing: Trouble.paused) }
    }

    @MainActor private func loadNow(_ keys: [Key]) async throws {
        // Marks those already here as in use, so they aren't cleared away for the new ones.
        for key in keys { _ = picture(key) }
        for key in keys where !has(key) {
            try Task.checkCancellation()
            if demands[key] == nil { order.append(key) }
            demands[key, default: []] += []
        }
        next()
        for key in keys where !has(key) {
            try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                if has(key) { c.resume(); return }
                if demands[key] == nil { order.append(key) }
                demands[key, default: []].append(c)
                next()
            }
        }
    }

    @MainActor private func next() {
        guard !Connection.shared.isBlocked else { return }
        while running.count < Self.atOnce {
            let key: Key
            if let i = order.firstIndex(where: { running[$0] == nil }) {
                key = order[i]
            } else if let i = wishes.firstIndex(where: { running[$0] == nil && !has($0) && !resting($0) }) {
                key = wishes.remove(at: i)
            } else {
                return
            }
            start(key)
        }
    }

    /// Leaves a tile that just failed alone for a while.
    @MainActor private func resting(_ key: Key) -> Bool {
        failures[key].map { Date().timeIntervalSince($0.last) < 4 } ?? false
    }

    @MainActor private func start(_ key: Key) {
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
        running[key] = snapshotter
        let number = ObjectIdentifier(snapshotter)
        snapshotter.start(with: DispatchQueue.global(qos: .userInitiated)) { [weak self] snapshot, error in
            guard let self else { return }
            let texture = snapshot.flatMap { self.texture($0, t) }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                // Not if it was stopped meanwhile.
                guard let now = self.running[key], ObjectIdentifier(now) == number else { return }
                self.finish(key, texture)
            } }
        }
    }

    @MainActor private func finish(_ key: Key, _ texture: MTLTexture?) {
        running[key] = nil
        if let texture {
            lock.lock()
            clock += 1
            ready[key] = texture
            used[key] = clock
            lock.unlock()
            trim(to: Self.most)
            failures[key] = nil
            order.removeAll { $0 == key }
            demands.removeValue(forKey: key)?.forEach { $0.resume() }
            arrived?()
        } else {
            let count = (failures[key]?.count ?? 0) + 1
            failures[key] = (count, Date())
            if demands[key] != nil {
                order.removeAll { $0 == key }
                if count < 6 {
                    // Try again after a breather: the map service turns people away when it's asked for a lot at once.
                    DispatchQueue.main.asyncAfter(deadline: .now() + Double(count) * 2) { [weak self] in
                        MainActor.assumeIsolated {
                            guard let self, self.demands[key] != nil else { return }
                            self.order.insert(key, at: 0)
                            self.next()
                        }
                    }
                } else {
                    failures[key] = nil
                    demands.removeValue(forKey: key)?.forEach { $0.resume(throwing: Trouble.unavailable) }
                }
            }
        }
        next()
    }

    /// Cuts the tile out of the snapshot. Where it ended up is asked from the snapshot itself, as MapKit may shift
    /// or zoom a little to suit itself.
    private func texture(_ snapshot: MKMapSnapshotter.Snapshot, _ t: TileID) -> MTLTexture? {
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

        let n = Int(Self.side * 2), row = n * 4
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: n, height: n, bitsPerComponent: 8, bytesPerRow: row, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue) else { return nil }
        context.interpolationQuality = .high
        let sx = Double(n) / wide, sy = Double(n) / high
        // Core Graphics counts from the bottom.
        context.draw(image, in: CGRect(x: -left * sx, y: Double(n) - (Double(image.height) - top) * sy, width: Double(image.width) * sx, height: Double(image.height) * sy))
        guard let data = context.data else { return nil }

        let d = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: n, height: n, mipmapped: true)
        d.usage = .shaderRead
        d.storageMode = .shared
        guard let texture = device.makeTexture(descriptor: d) else { return nil }
        texture.replace(region: MTLRegionMake2D(0, 0, n, n), mipmapLevel: 0, withBytes: data, bytesPerRow: row)
        // Smaller copies keep the distance from shimmering.
        if let buffer = commands?.makeCommandBuffer(), let blit = buffer.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
            buffer.commit()
            buffer.waitUntilCompleted()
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
    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.urlCache = URLCache(memoryCapacity: 8_000_000, diskCapacity: 200_000_000)
        c.requestCachePolicy = .returnCacheDataElseLoad
        c.timeoutIntervalForRequest = 20
        return URLSession(configuration: c)
    }()

    @MainActor func load(_ ids: Set<TileID>) async throws {
        let wanted = ids.filter { !land.has($0) }.map { task($0) }
        for t in wanted { try await t.value }
    }

    @MainActor private func task(_ id: TileID) -> Task<Void, Error> {
        if let t = tasks[id] { return t }
        let metered = Connection.shared.allowsMetered
        let t = Task { [land, session] in
            defer { tasks[id] = nil }
            let heights = try await Self.fetch(id, session, metered: metered)
            land.add(id, heights)
        }
        tasks[id] = t
        return t
    }

    private static func fetch(_ id: TileID, _ session: URLSession, metered: Bool) async throws -> [Float] {
        guard let url = URL(string: "https://s3.amazonaws.com/elevation-tiles-prod/terrarium/\(id.z)/\(id.x)/\(id.y).png") else { throw Trouble.unavailable }
        // Heights that are kept on the phone still come from there.
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 20)
        request.allowsExpensiveNetworkAccess = metered
        request.allowsCellularAccess = metered
        for attempt in 0..<3 {
            if attempt > 0 { try await Task.sleep(for: .seconds(Double(attempt))) }
            guard let (data, response) = try? await session.data(for: request), let http = response as? HTTPURLResponse else { continue }
            // Nothing there: sea.
            if http.statusCode == 404 || http.statusCode == 403 { return [Float](repeating: 0, count: TerrainMap.side * TerrainMap.side) }
            if http.statusCode == 200, let heights = TerrainMap.decode(data) { return heights }
        }
        throw Trouble.unavailable
    }
}
