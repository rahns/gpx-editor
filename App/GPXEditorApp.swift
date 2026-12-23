import SwiftUI

@main
struct GPXEditorApp: App {
    @StateObject private var model = EditorModel()
    @StateObject private var studio = StudioModel()
    @Environment(\.scenePhase) private var phase

    init() { BackgroundWork.shared.prepare() }

    var body: some Scene {
        WindowGroup {
            ContentView(model: model, studio: studio)
                .onOpenURL { model.requestOpen($0) }
                .task { await model.start() }
                .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in studio.freeMemory() }
        }
        .onChange(of: phase) { _, new in
            if new != .active { model.saveNow(); studio.saveNow(); studio.pause() }
        }
    }
}
