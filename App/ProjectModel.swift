import SwiftUI
import UniformTypeIdentifiers

/// The project as a whole: a route and the video made from it. Opens, saves and starts them, and never lets go of unsaved
/// work without asking.
@MainActor
final class ProjectModel: ObservableObject {
    enum Next: Equatable { case new, open(URL) }

    enum Sheet: Identifiable {
        case openGPX, openProject, saveGPX(URL), saveProject(URL)

        var id: String {
            switch self {
            case .openGPX: "openGPX"
            case .openProject: "openProject"
            case .saveGPX: "saveGPX"
            case .saveProject: "saveProject"
            }
        }
    }

    let editor: EditorModel
    let studio: StudioModel

    @Published var sheet: Sheet?
    /// What waits for an answer about the unsaved project.
    @Published var asking: Next?
    /// What to go on with once the project is saved.
    private var afterSaving: Next?
    /// What a sheet ended with; acted upon once it's gone, as nothing else can be shown before.
    private var picked: URL?
    private var saved: URL?

    private var started = false
    /// False until the last session is back; a file opened before that waits in `early`.
    private var ready = false
    private var early: URL?

    // Kept, as is the project itself, for when the app is closed and opened again.
    @AppStorage("projectSaved") private var isSaved = false
    @AppStorage("projectName") private var name = ""

    init(_ editor: EditorModel, _ studio: StudioModel) {
        self.editor = editor
        self.studio = studio
        editor.edited = { [weak self] in self?.touched() }
        studio.edited = { [weak self] in self?.touched() }
    }

    private func touched() { if isSaved { isSaved = false } }

    var isEmpty: Bool { editor.document == nil }

    func start() async {
        guard !started else { return }
        started = true
        await editor.restore()
        ready = true
        if let url = early { early = nil; request(.open(url)) }
    }

    /// From another app, such as Files or Mail. Whatever is on top of the app makes way for the question or the file.
    func receive(_ url: URL) {
        guard ready else { early = url; return }
        studio.pause()
        let root = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
        if let root, root.presentedViewController != nil { root.dismiss(animated: true) { self.request(.open(url)) } } else { request(.open(url)) }
    }

    // MARK: What the menus do

    func new() { request(.new) }
    func open(_ s: Sheet) {
        studio.pause()
        picked = nil
        sheet = s
    }

    /// Asks first if there's work that would be lost.
    private func request(_ next: Next) {
        studio.pause()
        if isEmpty || isSaved { go(next) } else { asking = next }
    }

    func saveFirst(_ next: Next) {
        asking = nil
        saveProject(then: next)
    }

    func discard(_ next: Next) {
        asking = nil
        go(next)
    }

    func picked(_ url: URL?) { picked = url; sheet = nil }
    func saved(_ url: URL?) { saved = url; sheet = nil }

    /// `was` is the sheet that has just gone.
    func sheetGone(_ was: Sheet?) {
        let url = picked, done = saved, next = afterSaving
        picked = nil
        saved = nil
        afterSaving = nil
        switch was {
        case .openGPX, .openProject: if let url { request(.open(url)) }
        case .saveGPX: if done != nil { editor.exported() }
        case .saveProject:
            // Without a place to save it, everything stays as it is.
            guard let done else { return }
            name = done.deletingPathExtension().lastPathComponent
            isSaved = true
            if let next { go(next) }
        case nil: break
        }
    }

    // MARK: Saving

    func saveGPX() {
        studio.pause()
        Task { if let url = await editor.makeFile() { sheet = .saveGPX(url) } }
    }

    func saveProject(then next: Next? = nil) {
        guard let document = editor.document, !editor.busy else { return }
        studio.pause()
        // The video may not have looked at the latest points yet, or at this file at all since the app was opened.
        studio.update(document, file: editor.fileName)
        editor.busy = true
        let file = studio.pack(Data(), estimated: SessionStore.estimated(document), file: editor.fileName)
        let title = (name.isEmpty ? (editor.fileName as NSString).deletingPathExtension : name) + "." + Project.fileExtension
        Task {
            defer { editor.busy = false }
            do {
                let url = try await Task.detached { [file] in
                    var file = file
                    file.gpx = Data(try EditorModel.bytes(of: document))
                    let data = try file.data()
                    // Read back, to be sure it can be opened again.
                    guard try Project(data).gpx == file.gpx else { throw GPXError.truncated }
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent(title)
                    try data.write(to: url, options: .atomic)
                    return url
                }.value
                afterSaving = next
                saved = nil
                sheet = .saveProject(url)
            } catch { editor.message = "Couldn't save the project. \(error.localizedDescription)" }
        }
    }

    // MARK: Opening

    private func go(_ next: Next) {
        switch next {
        case .new:
            editor.clear()
            studio.clear(settings: true)
            name = ""
            isSaved = false
        case .open(let url): Task { await load(url) }
        }
    }

    private struct Opened {
        let project: Project?
        let editor: GPXEditor
        let geometry: [ListGeometry]
    }

    /// Goes by what's in the file, so it doesn't matter which of the two menu items was used.
    private func load(_ url: URL) async {
        guard !editor.busy else { return }
        editor.busy = true
        defer { editor.busy = false }
        do {
            let o = try await Task.detached { () -> Opened in
                let data = try Self.read(url)
                let project = Project.isProject(data) ? try Project(data) : nil
                var e = GPXEditor(try GPXDocument(data: project?.gpx ?? data))
                if let project {
                    // Only those that are there, should the file have been changed by something else.
                    e.markEstimated(project.estimated.filter { $0.count == 2 }.map { PointRef(list: $0[0], index: $0[1]) }.filter { e[$0] != nil })
                }
                return Opened(project: project, editor: e, geometry: e.document.lists.map(ListGeometry.init))
            }.value
            if let p = o.project {
                studio.open(p, o.editor.document)
                editor.open(o.editor, o.geometry, name: p.file)
                name = url.deletingPathExtension().lastPathComponent
                isSaved = true
            } else {
                studio.clear(settings: false)
                editor.open(o.editor, o.geometry, name: url.lastPathComponent)
                name = ""
                isSaved = false
            }
        } catch { editor.message = "Couldn't open \(url.lastPathComponent). \(error.localizedDescription)" }
    }

    nonisolated private static func read(_ url: URL) throws -> Data {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var failure: NSError?
        var result: Result<Data, Error> = .failure(GPXError.empty)
        // Coordinated, so a file still in iCloud is downloaded first.
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &failure) { u in
            result = Result { try Data(contentsOf: u) }
        }
        if let failure { throw failure }
        return try result.get()
    }
}

/// The file part of the menu in both halves.
struct ProjectMenu: View {
    @ObservedObject var project: ProjectModel

    var body: some View {
        Section {
            Button("New Project", systemImage: "plus.square") { project.new() }
            Button("Open Project…", systemImage: "folder") { project.open(.openProject) }
            Button("Save Project…", systemImage: "square.and.arrow.down") { project.saveProject() }
        }
        Section {
            Button("Open GPX File…", systemImage: "point.topleft.down.to.point.bottomright.curvepath") { project.open(.openGPX) }
            Button("Save GPX File…", systemImage: "square.and.arrow.down.on.square") { project.saveGPX() }
        }
    }
}
