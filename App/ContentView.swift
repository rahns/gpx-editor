import SwiftUI

/// Opens files, and holds the video studio and the point editor.
struct ContentView: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var studio: StudioModel
    @State private var importing = false
    @State private var editing = false
    @State private var showingAbout = false

    var body: some View {
        ZStack {
            if model.document == nil {
                if !model.busy { welcome }
            } else {
                StudioView(studio: studio, fileName: model.fileName, open: { studio.pause(); importing = true }, editPoints: { studio.pause(); editing = true })
            }
            if model.busy {
                ProgressView().controlSize(.large).padding(24).background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onChange(of: model.drawing) { studio.update(model.document, file: model.fileName) }
        .sheet(isPresented: $importing) {
            DocumentPicker { url in
                importing = false
                if let url { model.requestOpen(url) }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $editing) { PointEditorView(model: model) }
        // The point editor shows its own messages.
        .alert("GPX to Reel", isPresented: Binding(get: { !editing && (model.message ?? studio.message) != nil },
                                                    set: { if !$0 { model.message = nil; studio.message = nil } })) {
            Button("OK") {}
        } message: { Text(model.message ?? studio.message ?? "") }
        .confirmationDialog("Open another file?", isPresented: Binding(get: { model.fileWaiting != nil }, set: { if !$0 { model.fileWaiting = nil } }),
                            titleVisibility: .visible, presenting: model.fileWaiting) { url in
            Button("Discard Edits and Open", role: .destructive) { model.open(url) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Your edits to the points of \(model.fileName) haven't been exported and will be lost.") }
        // A file sent from another app while the points are being edited.
        .onChange(of: model.fileWaiting) { _, url in if url != nil { editing = false } }
    }

    private var welcome: some View {
        VStack(spacing: 18) {
            Image(systemName: "globe.europe.africa.fill").font(.system(size: 56)).foregroundStyle(.tint).accessibilityHidden(true)
            Text("Turn your trip into a reel").font(.title2.weight(.bold)).multilineTextAlignment(.center)
            Text("Open a GPX file from Polarsteps, Strava, Garmin or any other app and watch your route come alive.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { importing = true } label: { Text("Open GPX File").font(.headline).frame(minWidth: 200) }
                .buttonStyle(.borderedProminent).controlSize(.large)
            Button("Help and About") { showingAbout = true }.font(.subheadline).padding(.top, 4)
        }
        .padding(32)
        .sheet(isPresented: $showingAbout) { AboutView(studio: studio) }
    }
}
