import SwiftUI

@main
struct GPXEditorApp: App {
    @StateObject private var model: EditorModel
    @StateObject private var studio: StudioModel
    @StateObject private var project: ProjectModel
    @Environment(\.scenePhase) private var phase

    init() {
        BackgroundWork.shared.prepare()
        // The app itself is only made once, so these are too.
        let model = EditorModel(), studio = StudioModel()
        _model = StateObject(wrappedValue: model)
        _studio = StateObject(wrappedValue: studio)
        _project = StateObject(wrappedValue: ProjectModel(model, studio))
    }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model, studio: studio, project: project)
                .onOpenURL { project.receive($0) }
                .task { await project.start() }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in studio.freeMemory() }
        }
        .onChange(of: phase) { _, new in
            if new != .active { model.saveNow(); studio.saveNow(); studio.pause() }
        }
    }
}
