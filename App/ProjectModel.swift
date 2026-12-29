import SwiftUI
import UniformTypeIdentifiers

/// The project as a whole: a route and the video made from it. Opens, saves and starts them, and never lets go of unsaved
/// work without asking.
@MainActor
final class ProjectModel: ObservableObject {
    enum Next: Equatable { case new, blank, open(URL) }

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

    /// Nothing that could be lost: no file, or a blank project nobody did anything in.
    var isEmpty: Bool { editor.document == nil || !editor.hasPoints && editor.editor?.undoLabel == nil && editor.editor?.redoLabel == nil }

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
        if let root = Self.root, root.presentedViewController != nil { root.dismiss(animated: true) { self.request(.open(url)) } } else { request(.open(url)) }
    }

    // MARK: What the menus do

    func new() { request(.new) }
    /// Without a file: the points are added on the map.
    func blank() { request(.blank) }
    func open(_ s: Sheet) {
        studio.pause()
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

    /// The picker is done. iOS may close it before or after it hands over the file, so nothing here goes by its closing.
    func picked(_ url: URL?) {
        sheet = nil
        guard let url else { return }
        Task {
            await sheetsGone()
            request(.open(url))
        }
    }

    func savedGPX(_ url: URL?) {
        sheet = nil
        if url != nil { editor.exported() }
    }

    func savedProject(_ url: URL?) {
        sheet = nil
        let next = afterSaving
        afterSaving = nil
        // Without a place to save it, everything stays as it is.
        guard let url else { return }
        name = url.deletingPathExtension().lastPathComponent
        isSaved = true
        if let next { go(next) }
    }

    private static var root: UIViewController? {
        UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow?.rootViewController }.first
    }

    /// A question or a message can't be shown while a picker is still on its way out.
    private func sheetsGone() async {
        for _ in 0..<40 where Self.root?.presentedViewController != nil { try? await Task.sleep(for: .milliseconds(50)) }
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
        case .blank:
            studio.clear(settings: true)
            name = ""
            isSaved = false
            do { try editor.openBlank() } catch { editor.message = "Couldn't start a blank project. \(error.localizedDescription)" }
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
                var e = GPXEditor(try GPXDocument(data: project?.gpx ?? data, allowingEmpty: project != nil))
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
