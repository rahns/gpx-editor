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
        guard isBlocked != wasBlocked else { return }
        wasBlocked = isBlocked
        changed?()
    }

    /// `mobileData`: on a metered connection, someone was warned and agreed to use it.
    func startExport(mobileData: Bool) {
        exporting = true
        agreed = isMetered && mobileData
        check()
    }

    func endExport() {
        exporting = false
        agreed = false
        check()
    }

    func agree() {
        agreed = true
        check()
    }

    func waitUntilAllowed() async throws {
        while isBlocked { try await Task.sleep(for: .milliseconds(400)) }
    }
}
