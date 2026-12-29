import Foundation

/// Keeps the file being worked on inside the app, so closing it (or a crash) loses nothing.
final class SessionStore: @unchecked Sendable {
    struct Info: Codable {
        var fileName: String
        var hasUnexportedChanges: Bool
        /// Points with a worked-out time, as [list, index].
        var estimated: [[Int]]
    }

    private let queue = DispatchQueue(label: "session")
    private let folder: URL
    private var file: URL { folder.appendingPathComponent("current.gpx") }
    private var infoFile: URL { folder.appendingPathComponent("info.json") }

    init() {
        folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Session", isDirectory: true)
    }

    /// Saves in order on one queue. `wait` is for when the app is about to be suspended.
    func save(_ document: GPXDocument, name: String, unexported: Bool, wait: Bool,
              failed: @escaping @Sendable (Error) -> Void) {
        let work: @Sendable () -> Void = { [self] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                try Data(document.serialized()).write(to: file, options: .atomic)
                let info = Info(fileName: name, hasUnexportedChanges: unexported, estimated: Self.estimated(document))
                try JSONEncoder().encode(info).write(to: infoFile, options: .atomic)
            } catch { failed(error) }
        }
        if wait { queue.sync(execute: work) } else { queue.async(execute: work) }
    }

    /// Points with a worked-out time, as [list, index].
    static func estimated(_ document: GPXDocument) -> [[Int]] {
        var out: [[Int]] = []
        // A list emptied by editing isn't there any more when the file is read again.
        for (l, list) in document.lists.filter({ !$0.points.isEmpty }).enumerated() {
            for (i, p) in list.points.enumerated() where p.flags.contains(.timeEstimated) { out.append([l, i]) }
        }
        return out
    }

    func clear() {
        queue.async { [self] in
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: infoFile)
        }
    }

    func load() -> (GPXEditor, Info)? {
        guard let data = try? Data(contentsOf: file), let document = try? GPXDocument(data: data, allowingEmpty: true) else { return nil }
        let info = (try? Data(contentsOf: infoFile)).flatMap { try? JSONDecoder().decode(Info.self, from: $0) }
            ?? Info(fileName: "Recovered.gpx", hasUnexportedChanges: true, estimated: [])
        var editor = GPXEditor(document)
        editor.markEstimated(info.estimated.filter { $0.count == 2 }.map { PointRef(list: $0[0], index: $0[1]) })
        return (editor, info)
    }
}
