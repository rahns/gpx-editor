import Foundation

/// Everything being worked on, as one file: the route, how its video looks, and what was chosen for single stretches and points.
struct Project {
    static let fileExtension = "gpxreel"
    private static let format = "gpx-to-reel"

    enum Trouble: LocalizedError {
        case notProject, tooNew
        var errorDescription: String? {
            switch self {
            case .notProject: "This isn't a GPX to Reel project."
            case .tooNew: "This project was made with a newer version of GPX to Reel."
            }
        }
    }

    /// The name of the GPX file.
    var file: String
    var gpx: Data
    /// Points with a worked-out time, as [list, index].
    var estimated: [[Int]] = []
    var settings: VideoSettings
    /// What the last look set, to tell what was changed by hand since.
    var look: VideoSettings?
    var choices: RouteChoices.Saved
    /// The person's own image for the traveller, as a PNG.
    var image: Data?

    static func isProject(_ data: Data) -> Bool {
        data.first { !GPXScanner.isSpace($0) } == UInt8(ascii: "{")
    }

    func data() throws -> Data {
        func object<T: Encodable>(_ v: T) throws -> Any { try JSONSerialization.jsonObject(with: JSONEncoder().encode(v)) }
        var all: [String: Any] = ["format": Self.format, "version": 1, "file": file, "gpx": gpx.base64EncodedString(), "estimated": estimated,
                                  "settings": try object(settings), "choices": try object(choices)]
        if let look { all["look"] = try object(look) }
        if let image { all["image"] = image.base64EncodedString() }
        return try JSONSerialization.data(withJSONObject: all, options: [.sortedKeys])
    }

    init(file: String, gpx: Data, estimated: [[Int]], settings: VideoSettings, look: VideoSettings?, choices: RouteChoices.Saved, image: Data?) {
        self.file = file
        self.gpx = gpx
        self.estimated = estimated
        self.settings = settings
        self.look = look
        self.choices = choices
        self.image = image
    }

    init(_ data: Data) throws {
        guard let all = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any], all["format"] as? String == Self.format,
              let text = all["gpx"] as? String, let gpx = Data(base64Encoded: text) else { throw Trouble.notProject }
        guard (all["version"] as? Int ?? 1) <= 1 else { throw Trouble.tooNew }
        func part(_ key: String) -> Data? { (all[key] as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) } }
        self.gpx = gpx
        file = all["file"] as? String ?? "Route.gpx"
        estimated = all["estimated"] as? [[Int]] ?? []
        settings = part("settings").map(VideoSettings.decode) ?? VideoSettings()
        look = part("look").map(VideoSettings.decode)
        choices = part("choices").flatMap { try? JSONDecoder().decode(RouteChoices.Saved.self, from: $0) } ?? RouteChoices().saved(nil, file: file)
        image = (all["image"] as? String).flatMap { Data(base64Encoded: $0) }
    }
}

/// Undo and redo for something that's small enough to keep whole copies of.
struct History<State: Equatable> {
    private(set) var before: [State] = []
    private(set) var after: [State] = []
    private var last = -Double.infinity
    private static var most: Int { 100 }

    var canUndo: Bool { !before.isEmpty }
    var canRedo: Bool { !after.isEmpty }

    /// Call after each change with how it was. Changes in quick succession, such as dragging a slider, are undone together.
    mutating func changed(from old: State, at time: Double) {
        if time - last > 0.7 || before.isEmpty { before.append(old) }
        if before.count > Self.most { before.removeFirst() }
        last = time
        after = []
    }

    mutating func undo(_ now: State) -> State? {
        guard let old = before.popLast() else { return nil }
        after.append(now)
        last = -.infinity
        return old
    }

    mutating func redo(_ now: State) -> State? {
        guard let next = after.popLast() else { return nil }
        before.append(now)
        last = -.infinity
        return next
    }
}
