import ActivityKit
import BackgroundTasks
import UIKit

/// Keeps a video going when the app is left, and shows how far it is in the Dynamic Island and on the Lock Screen.
///
/// iOS 26 has a task for exactly this, with its own progress display. Where that can't be used, iOS gives about half a
/// minute; then the video waits until the app is opened again, and the app's own Live Activity says so.
@MainActor
final class BackgroundWork {
    static let shared = BackgroundWork()

    /// The app isn't on the screen, so there's no graphics chip and no map service.
    private(set) var isAway = false { didSet { note() } }
    /// How often the app was left.
    private(set) var trips = 0
    /// Called when that changes.
    var changed: ((Bool) -> Void)?

    /// The same for those drawing the frames, who can't wait for the main thread every time.
    private final class Known: @unchecked Sendable {
        let lock = NSLock()
        var away = false, mayWork = true
    }
    nonisolated private static let known = Known()
    nonisolated static var now: (away: Bool, mayWork: Bool) {
        known.lock.lock()
        defer { known.lock.unlock() }
        return (known.away, known.mayWork)
    }

    private func note() {
        Self.known.lock.lock()
        Self.known.away = isAway
        Self.known.mayWork = mayWork
        Self.known.lock.unlock()
    }

    private var title = ""
    private var state = ReelAttributes.ContentState(part: 0, status: "")
    private var overall = 0.0
    /// Fine enough that every frame counts: iOS ends tasks that don't seem to get anywhere.
    private static let units = 1_000_000.0
    private var active = false
    private var systemTask: BGTask? { didSet { note() } }
    private var short = UIBackgroundTaskIdentifier.invalid { didSet { note() } }
    private var activity: Activity<ReelAttributes>?
    private var lastShown = Date.distantPast
    private var backup: Task<Void, Never>?
    private var started = Date()
    /// Why the video last had to wait, or can't go on for long in the background.
    private(set) var reason: String?

    /// A new one for every task, as iOS wants it: the app's bundle ID as it's installed, then something of our own. It has to
    /// fit one of the patterns in Info.plist.
    private static func identifier() -> String? {
        let patterns = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String] ?? []
        guard let app = Bundle.main.bundleIdentifier else { return nil }
        let id = "\(app).export.\(UUID().uuidString)"
        return patterns.contains { $0.hasSuffix("*") && id.hasPrefix($0.dropLast()) } ? id : nil
    }

    /// Once, when the app launches.
    func prepare() {
        let center = NotificationCenter.default
        center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BackgroundWork.shared.left() }
        }
        center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { BackgroundWork.shared.cameBack() }
        }
        center.addObserver(forName: UIApplication.willTerminateNotification, object: nil, queue: .main) { _ in Self.endAllBlocking() }
        // One left over from a video that was cut off.
        Task { await Self.endAll() }
    }

    // MARK: The video's side

    /// Only while the app is on the screen, after a tap.
    func begin(_ title: String) {
        self.title = title
        state = .init(part: 0, status: "Getting ready")
        overall = 0
        reason = nil
        active = true
        ask()
    }

    /// iOS's own display gets the progress over everything, as it should only go up; ours shows the step's.
    func report(_ part: Double, step: Double, _ status: String, waiting: Bool = false) {
        guard active else { return }
        let new = ReelAttributes.ContentState(part: step, status: status, isWaiting: waiting)
        let urgent = new.status != state.status || new.isWaiting != state.isWaiting
        state = new
        overall = part
        if #available(iOS 26.0, *), let task = systemTask as? BGContinuedProcessingTask {
            task.progress.completedUnitCount = Int64(part * Self.units)
            if urgent { task.updateTitle(title, subtitle: status) }
        }
        guard activity != nil, urgent || Date().timeIntervalSince(lastShown) > 2 else { return }
        show()
    }

    func end(_ message: String?) {
        guard active else { return }
        active = false
        backup?.cancel()
        systemTask?.setTaskCompleted(success: message != nil)
        systemTask = nil
        if let activity {
            // Stays for a while if the person is elsewhere, so they see it's ready.
            let stay = isAway && message != nil
            let last = ActivityContent(state: ReelAttributes.ContentState(part: 1, status: message ?? "", isDone: true), staleDate: nil)
            let short = self.short
            self.short = .invalid
            self.activity = nil
            Task {
                await activity.end(last, dismissalPolicy: stay ? .default : .immediate)
                if short != .invalid { UIApplication.shared.endBackgroundTask(short) }
            }
        } else { endShort() }
    }

    /// iOS has agreed to let the video go on for as long as it takes.
    var carriesOn: Bool { systemTask != nil }

    /// Whether there's time to work right now.
    var mayWork: Bool { !isAway || systemTask != nil || short != .invalid }

    /// `why` is for when it isn't simply that the time was up.
    func waitUntilOpen(_ why: String? = nil) async throws {
        if isAway, let why { reason = why }
        while isAway { try await Task.sleep(for: .milliseconds(300)) }
    }

    // MARK: The system's side

    private func ask() {
        guard systemTask == nil else { return }
        if #available(iOS 26.0, *) {
            guard let id = Self.identifier() else {
                reason = "The app was installed under another ID (\(Bundle.main.bundleIdentifier ?? "none")), so iOS doesn't allow long background work."
                startActivity()
                return
            }
            // Tasks of this kind may be registered at any time, each ID once.
            guard BGTaskScheduler.shared.register(forTaskWithIdentifier: id, using: .main, launchHandler: { task in
                MainActor.assumeIsolated { BackgroundWork.shared.run(task) }
            }) else {
                reason = "iOS didn't accept the background task's ID (\(id))."
                startActivity()
                return
            }
            let request = BGContinuedProcessingTaskRequest(identifier: id, title: title, subtitle: state.status)
            request.strategy = .fail
            do {
                try BGTaskScheduler.shared.submit(request)
                // It normally starts at once. If not, there's our own display.
                backup?.cancel()
                backup = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    guard !Task.isCancelled, let self, self.active, self.systemTask == nil, !self.isAway else { return }
                    self.reason = "iOS didn't start the background task."
                    self.startActivity()
                }
                return
            } catch {
                let e = error as NSError
                reason = "iOS refused the background task (\(e.domain) \(e.code))."
            }
        }
        startActivity()
    }

    private func run(_ task: BGTask) {
        guard active, systemTask == nil else { task.setTaskCompleted(success: false); return }
        backup?.cancel()
        systemTask = task
        started = Date()
        // Also when the person stops it in the Dynamic Island. The video then waits until the app is opened.
        task.expirationHandler = {
            DispatchQueue.main.async { MainActor.assumeIsolated { BackgroundWork.shared.lose(task) } }
        }
        if #available(iOS 26.0, *), let task = task as? BGContinuedProcessingTask {
            task.progress.totalUnitCount = Int64(Self.units)
            task.progress.completedUnitCount = Int64(overall * Self.units)
        }
        endShort()
        if let activity {
            self.activity = nil
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
    }

    private func lose(_ task: BGTask) {
        guard systemTask === task else { return }
        reason = "iOS ended the background task after \(Int(Date().timeIntervalSince(started))) seconds."
        systemTask = nil
        task.setTaskCompleted(success: false)
        if active, !isAway { startActivity() }
    }

    private func left() {
        isAway = true
        trips += 1
        if active, systemTask == nil { startShort() }
        changed?(true)
    }

    private func cameBack() {
        guard isAway else { return }
        isAway = false
        endShort()
        if active, systemTask == nil, activity == nil { ask() }
        changed?(false)
    }

    /// About half a minute.
    private func startShort() {
        guard short == .invalid else { return }
        short = UIApplication.shared.beginBackgroundTask(withName: "video") {
            MainActor.assumeIsolated { BackgroundWork.shared.outOfTime() }
        }
    }

    private func outOfTime() {
        let ending = short
        short = .invalid
        state.status = "Open GPX to Reel to carry on"
        state.isWaiting = true
        let content = self.content, activity = self.activity
        Task {
            // The app stops as soon as this is given back, so first the message.
            await activity?.update(content)
            UIApplication.shared.endBackgroundTask(ending)
        }
    }

    private func endShort() {
        guard short != .invalid else { return }
        UIApplication.shared.endBackgroundTask(short)
        short = .invalid
    }

    // MARK: Our own display

    private var content: ActivityContent<ReelAttributes.ContentState> {
        ActivityContent(state: state, staleDate: Date().addingTimeInterval(120))
    }

    private func startActivity() {
        guard activity == nil, ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        activity = try? Activity.request(attributes: ReelAttributes(title: title), content: content)
        lastShown = Date()
    }

    private func show() {
        lastShown = Date()
        let content = self.content, activity = self.activity
        Task { await activity?.update(content) }
    }

    private nonisolated static func endAll() async {
        for a in Activity<ReelAttributes>.activities { await a.end(nil, dismissalPolicy: .immediate) }
    }

    /// The app is about to end, so this waits for a moment.
    private nonisolated static func endAllBlocking() {
        let done = DispatchSemaphore(value: 0)
        Task.detached {
            await endAll()
            done.signal()
        }
        _ = done.wait(timeout: .now() + 2)
    }
}
