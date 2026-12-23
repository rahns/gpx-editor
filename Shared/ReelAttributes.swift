import ActivityKit

/// The video being made, for the Dynamic Island and the Lock Screen. Part of the app and of its widget extension.
struct ReelAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        /// 0…1.
        var part: Double
        var status: String
        var isWaiting = false
        var isDone = false
    }

    var title: String
}
