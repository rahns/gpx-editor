import Combine
import Foundation
import Network

/// Whether maps may be downloaded over the connection the phone has right now.
@MainActor
final class Connection: ObservableObject {
    static let shared = Connection()
    private static let key = "wifiOnly"

    /// Mobile data, or someone's hotspot.
    @Published private(set) var isMetered = false
    /// No connection at all.
    @Published private(set) var isOffline = false
    @Published var wifiOnly = UserDefaults.standard.bool(forKey: Connection.key) {
        didSet {
            UserDefaults.standard.set(wifiOnly, forKey: Self.key)
            check()
        }
    }
    /// A video being made may only use mobile data after someone said so.
    @Published private(set) var exporting = false
    @Published private(set) var agreed = false

    /// The video being made does without what isn't on the phone. Settled when it starts, or by the person when the connection is lost.
    @Published private(set) var makesDo = false { didSet { note() } }

    /// The same as `makesDo || cannotLoad`, for those drawing the frames, who can't wait for the main thread every time.
    private final class Known: @unchecked Sendable {
        let lock = NSLock()
        var without = false
    }
    nonisolated private static let known = Known()
    nonisolated static var isWithout: Bool {
        known.lock.lock()
        defer { known.lock.unlock() }
        return known.without
    }

    private func note() {
        let v = makesDo || cannotLoad
        Self.known.lock.lock()
        Self.known.without = v
        Self.known.lock.unlock()
    }

    /// Called when downloading stops being allowed, or is allowed again.
    var changed: (() -> Void)?

    private let monitor = NWPathMonitor()
    private var known = false
    private var wasBlocked = false

    var allowsMetered: Bool { !wifiOnly && (!exporting || agreed) }
    var isBlocked: Bool { !allowsMetered && (isMetered || !known) }

    private init() {
        wasBlocked = wifiOnly
        monitor.pathUpdateHandler = { [weak self] path in
            let metered = path.isExpensive || path.usesInterfaceType(.cellular)
            let offline = path.status != .satisfied
            MainActor.assumeIsolated { self?.update(metered, offline) }
        }
        monitor.start(queue: .main)
    }

    /// Nothing can be downloaded right now, for whatever reason.
    var cannotLoad: Bool { isOffline || isBlocked }

    private func update(_ metered: Bool, _ offline: Bool) {
        known = true
        let back = isOffline && !offline
        if offline != isOffline { isOffline = offline }
        defer { if back { changed?() } }
        if metered != isMetered { isMetered = metered }
        check()
    }

    private func check() {
        note()
        guard isBlocked != wasBlocked else { return }
        wasBlocked = isBlocked
        changed?()
    }

    /// `mobileData`: on a metered connection, someone was warned and agreed to use it.
    func startExport(mobileData: Bool) {
        exporting = true
        agreed = isMetered && mobileData
        check()
        makesDo = cannotLoad
    }

    func endExport() {
        exporting = false
        makesDo = false
        agreed = false
        check()
    }

    func agree() {
        agreed = true
        check()
    }

    /// Goes on with the maps on the phone.
    func makeDo() { makesDo = true }

    /// Until something can be downloaded again, or isn't wanted any more.
    func waitUntilBack() async throws {
        while cannotLoad, !makesDo { try await Task.sleep(for: .milliseconds(400)) }
    }
}
