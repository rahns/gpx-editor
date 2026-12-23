import SwiftUI

/// The two halves of the app, side by side: the points of a file, and the video made from it.
struct ContentView: View {
    enum Half: Hashable { case points, video }

    @ObservedObject var model: EditorModel
    @ObservedObject var studio: StudioModel
    @State private var half = Half.points
    @State private var importing = false
    /// The points changed since the video last heard of them.
    @State private var changed = false

    var body: some View {
        TabView(selection: $half) {
            points
                // The map goes on underneath.
                .toolbarBackground(.visible, for: .tabBar)
                .tabItem { Label("GPX Editor", systemImage: "point.topleft.down.to.point.bottomright.curvepath") }
                .tag(Half.points)
            video
                .toolbarBackground(.visible, for: .tabBar)
                .tabItem { Label("Video Editor", systemImage: "film") }
                .tag(Half.video)
        }
        .overlay {
            if model.busy {
                ProgressView().controlSize(.large).padding(24).background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
        }
        // The video is only worked out when it's looked at, so editing stays quick.
        .onChange(of: model.drawing) { changed = true; tellStudio() }
        .onChange(of: half) { _, new in
            if new == .video {
                model.selection = .none
                model.mode = .browse
                tellStudio()
            } else {
                studio.pause()
            }
        }
        .sheet(isPresented: $importing) {
            DocumentPicker { url in
                importing = false
                if let url { model.requestOpen(url) }
            }
            .ignoresSafeArea()
        }
        .alert("GPX to Reel", isPresented: Binding(get: { (model.message ?? studio.message) != nil },
                                                    set: { if !$0 { model.message = nil; studio.message = nil } })) {
            Button("OK") {}
        } message: { Text(model.message ?? studio.message ?? "") }
        .confirmationDialog("Open another file?", isPresented: Binding(get: { model.fileWaiting != nil }, set: { if !$0 { model.fileWaiting = nil } }),
                            titleVisibility: .visible, presenting: model.fileWaiting) { url in
            Button("Discard Edits and Open", role: .destructive) { model.open(url) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Your edits to the points of \(model.fileName) haven't been exported and will be lost.") }
    }

    private func tellStudio() {
        guard changed, half == .video else { return }
        changed = false
        studio.update(model.document, file: model.fileName)
    }

    private func open() {
        studio.pause()
        importing = true
    }

    @ViewBuilder private var points: some View {
        if model.document != nil {
            PointEditorView(model: model, studio: studio, open: open)
        } else {
            WelcomeView(studio: studio, busy: model.busy, symbol: "point.topleft.down.to.point.bottomright.curvepath", title: "Edit a GPX file",
                        text: "Open a file to see its points on a map, then move, add, change or delete them.", open: open)
        }
    }

    @ViewBuilder private var video: some View {
        if model.document != nil {
            StudioView(studio: studio, fileName: model.fileName, waiting: changed, open: open, editPoints: { half = .points })
        } else {
            WelcomeView(studio: studio, busy: model.busy, symbol: "globe.europe.africa.fill", title: "Turn your trip into a reel",
                        text: "Open a GPX file from Polarsteps, Strava, Garmin or any other app and watch your route come alive.", open: open)
        }
    }
}

/// What a half shows before there's a file.
private struct WelcomeView: View {
    let studio: StudioModel
    let busy: Bool
    let symbol: String
    let title: String
    let text: String
    let open: () -> Void
    @State private var showingAbout = false

    var body: some View {
        VStack(spacing: 18) {
            if !busy {
                Image(systemName: symbol).font(.system(size: 56)).foregroundStyle(.tint).accessibilityHidden(true)
                Text(title).font(.title2.weight(.bold)).multilineTextAlignment(.center)
                Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
                Button(action: open) { Text("Open GPX File").font(.headline).frame(minWidth: 200) }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                Button("Help and About") { showingAbout = true }.font(.subheadline).padding(.top, 4)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $showingAbout) { AboutView(studio: studio) }
    }
}
