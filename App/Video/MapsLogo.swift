import MapKit
import UIKit

/// The Maps logo that Apple puts on every map, cut out of one of its own pictures so it's always the real one.
enum MapsLogo {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var image: UIImage?
    }

    private static let box = Box()
    @MainActor private static var working = false
    /// Trying again and again wouldn't help if Apple's pictures ever look different.
    @MainActor private static var tries = 0
    private static var file: URL { FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("maps-logo.png") }

    /// White, and see-through around it. From any thread.
    static var image: UIImage? {
        box.lock.lock()
        defer { box.lock.unlock() }
        return box.image
    }

    private static func keep(_ i: UIImage) {
        box.lock.lock()
        box.image = i
        box.lock.unlock()
    }

    /// Gets it ready if it isn't yet. `done` is called when it has just arrived.
    @MainActor static func prepare(_ done: @escaping () -> Void) {
        guard image == nil, !working else { return }
        if let data = try? Data(contentsOf: file), let i = UIImage(data: data) {
            keep(i)
            done()
            return
        }
        guard !Connection.shared.cannotLoad, tries < 4 else { return }
        tries += 1
        working = true
        // Empty sea, in the dark: a bright logo on one flat colour.
        let options = MKMapSnapshotter.Options()
        let (x, y) = Geo.project(-38, -128)
        options.mapRect = MKMapRect(x: x, y: y, width: 320_000, height: 200_000)
        options.size = CGSize(width: 320, height: 200)
        let map = MKStandardMapConfiguration(elevationStyle: .flat)
        map.pointOfInterestFilter = .excludingAll
        options.preferredConfiguration = map
        options.traitCollection = UITraitCollection(traitsFrom: [UITraitCollection(displayScale: 3), UITraitCollection(userInterfaceStyle: .dark)])
        MKMapSnapshotter(options: options).start(with: DispatchQueue.global(qos: .utility)) { snapshot, _ in
            let found = (snapshot?.image.cgImage).flatMap { cut($0, scale: Double($0.width) / 320) }.map { UIImage(cgImage: $0) }
            if let found {
                keep(found)
                try? found.pngData()?.write(to: file, options: .atomic)
            }
            DispatchQueue.main.async { MainActor.assumeIsolated {
                working = false
                if found != nil { done() }
            } }
        }
    }

    /// The logo stands at the bottom, as does the smaller word "Legal", which is of no use in a video.
    private static func cut(_ image: CGImage, scale: Double) -> CGImage? {
        guard let p = PictureData.context(image.width, image.height) else { return nil }
        p.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let data = p.data else { return nil }
        let mark = LogoCutter.find(data.assumingMemoryBound(to: UInt8.self), width: image.width, height: image.height, row: p.bytesPerRow, scale: scale)
        guard let mark, let out = PictureData.context(mark.width, mark.height), let to = out.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        for y in 0..<mark.height {
            for x in 0..<mark.width { for c in 0..<4 { to[y * out.bytesPerRow + x * 4 + c] = mark.alpha[y * mark.width + x] } }
        }
        return out.makeImage()
    }
}
