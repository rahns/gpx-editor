import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

extension PictureData {
    /// `image` with its see-through parts kept.
    convenience init?(_ image: CGImage) {
        let w = image.width, h = image.height
        guard w > 0, h > 0, let context = Self.context(w, h) else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = context.data else { return nil }
        self.init(width: w, height: h, bgra: data, bytesPerRow: context.bytesPerRow)
    }

    static func context(_ width: Int, _ height: Int) -> CGContext? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        return CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space,
                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    }
}

/// Keeps map pictures and heights of the land on the phone for a while, so making a video of the same route again doesn't
/// fetch them again. Kept within a limit and for a month at most: Apple only allows its maps to be stored temporarily.
final class MapCache: @unchecked Sendable {
    static let shared = MapCache()

    /// In megabytes.
    static let limits = [250, 500, 1000, 2000, 5000]
    static let usualLimit = 5000
    private static let limitKey = "mapCacheLimit"
    private static let oldest: TimeInterval = 30 * 24 * 3600

    private let folder: URL
    private let queue = DispatchQueue(label: "map cache", qos: .utility)
    private let lock = NSLock()
    private var written = 0
    private var everything = 0
    private var held = false
    /// Heights of the land, as they came from the server.
    let heights: URLCache

    var limit: Int {
        let v = UserDefaults.standard.integer(forKey: Self.limitKey)
        // Larger ones could be chosen once.
        return v > 0 ? min(v, Self.limits.last!) : Self.usualLimit
    }

    private init() {
        let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        folder = caches.appendingPathComponent("MapPictures", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let set = UserDefaults.standard.integer(forKey: Self.limitKey), limit = set > 0 ? min(set, Self.limits.last!) : Self.usualLimit
        heights = URLCache(memoryCapacity: 8_000_000, diskCapacity: Self.heightBytes(limit), directory: caches.appendingPathComponent("Heights", isDirectory: true))
        queue.async { self.trim() }
    }

    private static func heightBytes(_ limit: Int) -> Int { limit * 1_000_000 / 5 }

    private func file(_ name: String) -> URL { folder.appendingPathComponent(name + ".jpg") }

    func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: file(name).path) }

    func picture(_ name: String) -> PictureData? {
        let url = file(name)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary),
              let picture = PictureData(image) else { return nil }
        // The date it was last used, for clearing out the oldest.
        try? FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return picture
    }

    func remove(_ name: String) { try? FileManager.default.removeItem(at: file(name)) }

    @discardableResult
    func add(_ name: String, _ image: CGImage) -> Bool {
        let data = NSMutableData()
        guard let to = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return false }
        CGImageDestinationAddImage(to, image, [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
        guard CGImageDestinationFinalize(to) else { return false }
        // Clearing may have removed the folder.
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard (try? (data as Data).write(to: file(name), options: .atomic)) != nil else { return false }
        lock.lock()
        written += data.length
        everything += data.length
        let full = written > 50_000_000
        if full { written = 0 }
        lock.unlock()
        if full { queue.async { self.trim() } }
        return true
    }

    /// Bytes of all pictures added since the app was opened.
    var added: Int {
        lock.lock()
        defer { lock.unlock() }
        return everything
    }

    /// While a video is made, nothing it may still need is cleared out.
    func hold(_ on: Bool) {
        lock.lock()
        held = on
        lock.unlock()
        if !on { queue.async { self.trim() } }
    }

    private struct Entry { let url: URL, bytes: Int, used: Date, made: Date }

    private func entries() -> [Entry] {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .creationDateKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))) ?? []
        return urls.compactMap { url in
            guard let v = try? url.resourceValues(forKeys: keys) else { return nil }
            return Entry(url: url, bytes: v.fileSize ?? 0, used: v.contentModificationDate ?? .distantPast, made: v.creationDate ?? .distantPast)
        }
    }

    private func trim() {
        lock.lock()
        let wait = held
        lock.unlock()
        guard !wait else { return }
        let old = Date().addingTimeInterval(-Self.oldest)
        var all: [Entry] = []
        for e in entries() {
            if e.made < old { try? FileManager.default.removeItem(at: e.url) } else { all.append(e) }
        }
        let most = limit * 1_000_000 - Self.heightBytes(limit)
        var total = all.reduce(0) { $0 + $1.bytes }
        guard total > most else { return }
        for e in all.sorted(by: { $0.used < $1.used }) {
            // A little further than needed, so it isn't done over and over.
            if total <= most * 9 / 10 { break }
            try? FileManager.default.removeItem(at: e.url)
            total -= e.bytes
        }
    }

    // MARK: For the settings

    func setLimit(_ megabytes: Int) async -> Int {
        UserDefaults.standard.set(megabytes, forKey: Self.limitKey)
        heights.diskCapacity = Self.heightBytes(megabytes)
        return await onQueue { self.trim(); return self.bytes() }
    }

    func used() async -> Int { await onQueue { self.bytes() } }

    func clear() async -> Int {
        await onQueue {
            try? FileManager.default.removeItem(at: self.folder)
            try? FileManager.default.createDirectory(at: self.folder, withIntermediateDirectories: true)
            self.heights.removeAllCachedResponses()
            // The heights are removed a moment later; what's left of them now doesn't count.
            return 0
        }
    }

    private func bytes() -> Int { entries().reduce(0) { $0 + $1.bytes } + heights.currentDiskUsage }

    private func onQueue(_ work: @escaping @Sendable () -> Int) async -> Int {
        await withCheckedContinuation { c in queue.async { c.resume(returning: work()) } }
    }
}
