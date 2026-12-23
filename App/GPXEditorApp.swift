import SwiftUI

@main
struct GPXEditorApp: App {
    @StateObject private var model = EditorModel()
    @Environment(\.scenePhase) private var phase

    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .onOpenURL { model.requestOpen($0) }
                .task { await model.start() }
        }
        .onChange(of: phase) { _, new in
            if new != .active { model.saveNow() }
        }
    }
}
