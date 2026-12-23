import SwiftUI

/// The main screen: the preview on top, always in sight, and every choice below it.
struct StudioView: View {
    @ObservedObject var studio: StudioModel
    let fileName: String
    /// There's a newer route on its way.
    let waiting: Bool
    let project: ProjectModel
    let editPoints: () -> Void
    @State private var tab = Tab.looks
    @State private var making = false
    @State private var showingAbout = false
    @State private var full = false

    enum Tab: String, CaseIterable {
        case looks = "Looks", story = "Story", map = "Map", camera = "Camera", speed = "Speed", traveller = "Traveller", line = "Line", pins = "Points", text = "Text", format = "Format"

        var symbol: String {
            switch self {
            case .looks: "wand.and.stars"
            case .story: "flag.fill"
            case .map: "globe.europe.africa.fill"
            case .camera: "video.fill"
            case .speed: "gauge.with.needle"
            case .traveller: "figure.walk"
            case .line: "point.topleft.down.to.point.bottomright.curvepath"
            case .pins: "mappin.and.ellipse"
            case .text: "textformat"
            case .format: "aspectratio"
            }
        }
    }

    var body: some View {
        GeometryReader { g in
            VStack(spacing: 0) {
                topBar
                if let board = studio.board {
                    PreviewView(playback: studio.playback, studio: studio, board: board) { full = true }
                        .frame(height: max(g.size.height * 0.47, 120))
                    tabs
                    StudioOptions(studio: studio, tab: tab, board: board)
                } else if let route = studio.broken {
                    ContentUnavailableView("Can't Make Videos", systemImage: "exclamationmark.triangle", description: Text(route))
                } else if waiting || studio.building {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if studio.route == nil, studio.choices.hiddenLists.isEmpty {
                    ContentUnavailableView {
                        Label("No Route in This File", systemImage: "point.topleft.down.to.point.bottomright.curvepath")
                    } description: {
                        Text("A video needs at least two points.")
                    } actions: {
                        Button("Edit Points", action: editPoints).buttonStyle(.borderedProminent)
                    }
                } else {
                    ContentUnavailableView {
                        Label("All Tracks Are Hidden", systemImage: "eye.slash")
                    } actions: {
                        Button("Show All Tracks") { studio.choices.hiddenLists = [] }.buttonStyle(.borderedProminent)
                    }
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .sheet(isPresented: $making, onDismiss: { studio.finishMaking() }) { MakeVideoView(studio: studio) }
        .sheet(isPresented: $showingAbout) { AboutView(studio: studio) }
        .fullScreenCover(isPresented: $full) { FullPreview(playback: studio.playback, studio: studio) }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Menu {
                ProjectMenu(project: project)
                Divider()
                Button("About", systemImage: "info.circle") { showingAbout = true }
            } label: {
                HStack(spacing: 6) {
                    Text(fileName).font(.headline).lineLimit(1).truncationMode(.middle)
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary).accessibilityHidden(true)
                }
                .foregroundStyle(Color.primary)
                .frame(minHeight: 44)
            }
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                icon("Undo", "arrow.uturn.backward") { studio.undo() }.disabled(!studio.history.canUndo)
                icon("Redo", "arrow.uturn.forward") { studio.redo() }.disabled(!studio.history.canRedo)
            }
            Button { studio.pause(); making = true } label: {
                Text("Make Video").font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .disabled(studio.board == nil)
        }
        .padding(.horizontal, 16)
    }

    private func icon(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 17, weight: .medium)).frame(width: 40, height: 44).contentShape(.rect)
        }
        .accessibilityLabel(title)
    }

    private var tabs: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 4) {
                    ForEach(Tab.allCases, id: \.self) { t in
                        Button { tab = t; withAnimation { scroll.scrollTo(t, anchor: .center) } } label: {
                            VStack(spacing: 4) {
                                Image(systemName: t.symbol).font(.system(size: 17, weight: .medium)).frame(height: 20).accessibilityHidden(true)
                                Text(t.rawValue).font(.caption2.weight(.medium))
                            }
                            .frame(minWidth: 62, minHeight: 48)
                            .foregroundStyle(tab == t ? Color.accentColor : Color.secondary)
                            .background(tab == t ? Color.accentColor.opacity(0.13) : Color.clear, in: .rect(cornerRadius: 12))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(tab == t ? .isSelected : [])
                        .id(t)
                    }
                }
                .padding(.horizontal, 12)
            }
        }
        .padding(.vertical, 4)
    }
}

struct PreviewView: View {
    @ObservedObject var playback: Playback
    @ObservedObject private var connection = Connection.shared
    let studio: StudioModel
    let board: Storyboard
    let enlarge: () -> Void

    init(playback: Playback, studio: StudioModel, board: Storyboard, enlarge: @escaping () -> Void) {
        self.playback = playback
        self.studio = studio
        self.board = board
        self.enlarge = enlarge
    }

    var body: some View {
        VStack(spacing: 2) {
            ZStack {
                if let image = playback.image {
                    Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(.rect(cornerRadius: 12))
                } else {
                    RoundedRectangle(cornerRadius: 12).fill(Color(.secondarySystemFill)).aspectRatio(board.settings.aspect.ratio, contentMode: .fit)
                }
                if let problem = playback.problem {
                    Text(problem).font(.footnote).padding(10).background(.regularMaterial, in: .rect(cornerRadius: 10)).padding()
                }
            }
            .overlay(alignment: .topTrailing) {
                if playback.loading, !connection.cannotLoad {
                    ProgressView().controlSize(.small).tint(.white).padding(7).background(.black.opacity(0.35), in: .circle).padding(8)
                        .accessibilityLabel("Loading the map")
                }
            }
            .overlay(alignment: .bottom) {
                if playback.loading, connection.cannotLoad {
                    Label(connection.isOffline ? "Offline: showing the maps on this phone" : "Waiting for Wi‑Fi to load maps", systemImage: "wifi.slash").font(.caption.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 7).background(.regularMaterial, in: .capsule).padding(8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .onTapGesture { studio.togglePlay() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Preview of the video")
            HStack(spacing: 6) {
                PlayControls(playback: playback, studio: studio, duration: board.duration)
                Button(action: enlarge) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right").font(.system(size: 16, weight: .medium)).frame(width: 40, height: 40).contentShape(.rect)
                }
                .accessibilityLabel("Full Screen")
            }
        }
        .padding(.horizontal, 12)
    }
}

struct PlayControls: View {
    @ObservedObject var playback: Playback
    let studio: StudioModel
    let duration: Double

    var body: some View {
        HStack(spacing: 10) {
            Button { studio.togglePlay() } label: {
                Image(systemName: playback.playing ? "pause.fill" : "play.fill").font(.system(size: 19)).frame(width: 44, height: 40).contentShape(.rect)
            }
            .accessibilityLabel(playback.playing ? "Pause" : "Play")
            Slider(value: Binding(get: { min(playback.time, duration) }, set: { studio.seek($0) }), in: 0...max(duration, 0.1))
                .accessibilityLabel("Place in the video")
            Text("\(clock(playback.time)) / \(clock(duration))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }

    private func clock(_ t: Double) -> String {
        let s = Int(t.rounded())
        return "\(s / 60):" + String(format: "%02d", s % 60)
    }
}

/// Nothing but the video. Wide ones lie on their side, for a phone that's turned.
struct FullPreview: View {
    @ObservedObject var playback: Playback
    @ObservedObject var studio: StudioModel
    @Environment(\.dismiss) private var dismiss
    @State private var controls = true

    var body: some View {
        let wide = (studio.board?.settings.aspect.ratio ?? 1) > 1.1
        GeometryReader { g in
            screen
                .frame(width: wide ? g.size.height : g.size.width, height: wide ? g.size.width : g.size.height)
                .rotationEffect(.degrees(wide ? 90 : 0))
                .frame(width: g.size.width, height: g.size.height)
        }
        .background(.black)
        .statusBarHidden()
        .persistentSystemOverlays(controls ? .automatic : .hidden)
        .environment(\.colorScheme, .dark)
        .onAppear { studio.isFull = true; if !playback.playing { studio.togglePlay() } }
        .onDisappear { studio.isFull = false }
        .onChange(of: playback.playing) { _, now in if !now { withAnimation { controls = true } } }
        // The controls get out of the way while it plays.
        .task(id: "\(controls) \(playback.playing)") {
            guard controls, playback.playing else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { withAnimation { controls = false } }
        }
    }

    private var screen: some View {
        ZStack {
            if let image = playback.image { Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: .fit) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .contentShape(.rect)
        .onTapGesture { withAnimation { controls.toggle() } }
        .accessibilityAction(named: "Show or Hide Controls") { controls.toggle() }
        .overlay(alignment: .topTrailing) {
            if controls {
                Button { dismiss() } label: {
                    Image(systemName: "xmark").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44).background(.regularMaterial, in: .circle).contentShape(.circle)
                }
                .buttonStyle(.plain).padding(16).accessibilityLabel("Close")
            }
        }
        .overlay(alignment: .bottom) {
            if controls {
                PlayControls(playback: playback, studio: studio, duration: studio.board?.duration ?? 0)
                    .padding(.horizontal, 12).padding(.vertical, 4).background(.regularMaterial, in: .rect(cornerRadius: 16)).padding(16)
            }
        }
    }
}

struct MakeVideoView: View {
    @ObservedObject var studio: StudioModel
    @ObservedObject private var connection = Connection.shared
    @Environment(\.dismiss) private var dismiss
    @State private var inClips = false
    @State private var warning = false
    @State private var sharing = false
    @State private var saved = false
    @State private var saving = false
    @State private var copied = false
    @State private var problem: String?

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Make Video")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        if !working { Button("Close") { dismiss() } }
                    }
                }
        }
        .alert("You're on Mobile Data", isPresented: $warning) {
            Button("Continue") { studio.make(inClips: inClips, mobileData: true) }
            Button("Only Use Maps on This Phone") { studio.make(inClips: inClips, mobileData: false) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Making a video can download a lot of map pictures. On mobile data or a hotspot, that can use up your allowance or cost extra.")
        }
        .interactiveDismissDisabled(working)
        .presentationDetents([.medium, .large])
    }

    private var working: Bool { if case .working = studio.making { true } else { false } }

    init(studio: StudioModel) { self.studio = studio }

    private func begin() {
        if connection.isMetered, !connection.wifiOnly { warning = true } else { studio.make(inClips: inClips, mobileData: false) }
    }

    @ViewBuilder private var content: some View {
        switch studio.making {
        case .no: start
        case .working(let now): progress(now)
        case .done(let urls): finished(urls)
        case .failed(let why):
            ContentUnavailableView {
                Label("The Video Wasn't Made", systemImage: "exclamationmark.triangle")
            } description: { Text(why) } actions: {
                Button("Try Again", action: begin).buttonStyle(.borderedProminent)
            }
        }
    }

    private var start: some View {
        let s = studio.settings, size = s.pixelSize, clips = studio.board?.clips.count ?? 1
        return Form {
            Section {
                Picker("Save as", selection: $inClips) {
                    Text("One Video").tag(false)
                    Text("Separate Clips").tag(true)
                }
                .pickerStyle(.segmented)
                .disabled(clips < 2)
            } footer: {
                Text(inClips ? "\(clips) clips, one for each stretch between two stops. Handy for putting photos in between."
                    : "All in one, \(Int((studio.board?.duration ?? 0).rounded())) seconds long.")
            }
            Section {
                LabeledContent("Size", value: "\(size.width) × \(size.height)")
                LabeledContent("Frames per Second", value: "\(s.fps)")
            }
            Section {
                Toggle("Wi‑Fi Only", isOn: $connection.wifiOnly)
            } footer: {
                if connection.isBlocked || connection.isOffline {
                    Text((connection.isOffline ? "The phone is offline. " : "The phone isn't on Wi‑Fi. ")
                        + "The video uses the best maps already on the phone, from the preview or earlier videos. Where they're missing, it's less sharp.")
                } else { Text("Once the map has loaded, you can use other apps while the video is made.") }
            }
            Section {
                Button { begin() } label: { Text("Start").font(.headline).frame(maxWidth: .infinity) }
            }
        }
    }

    private static var leaving: String {
        if BackgroundWork.shared.carriesOn { return "You can use other apps now. It carries on more slowly there, and the Dynamic Island shows how far it is." }
        return "You can leave the app for about half a minute. After that it waits until you're back."
    }

    private func progress(_ now: VideoExporter.Progress) -> some View {
        VStack(spacing: 18) {
            Text(min(max(now.step, 0), 1), format: .percent.precision(.fractionLength(0))).font(.system(size: 52, weight: .bold, design: .rounded)).monospacedDigit()
            ProgressView(value: min(max(now.step, 0), 1)).padding(.horizontal, 40)
            Text(now.number).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
            if now.stage == .loading, connection.cannotLoad, !connection.makesDo {
                Label(connection.isOffline ? "Waiting for a Connection" : "Waiting for Wi‑Fi", systemImage: "wifi.slash").font(.subheadline.weight(.semibold))
                if !connection.isOffline, !connection.wifiOnly { Button("Use Mobile Data") { connection.agree() }.buttonStyle(.bordered) }
                Button("Use Maps on This Phone") { connection.makeDo() }.buttonStyle(.bordered)
                Text("Where they're missing, the video is less sharp.").font(.subheadline).foregroundStyle(.secondary)
            } else {
                Text(now.stage == .loading ? "Loading the map" : "Drawing the video").font(.subheadline.weight(.semibold))
                if now.stage == .loading, let size = now.size {
                    Text("About \(size)").font(.subheadline).monospacedDigit().foregroundStyle(.secondary)
                }
                Text(now.stage == .loading ? "Keep the app open for this part: iOS only loads maps while it's on the screen." : Self.leaving)
                    .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 32)
            }
            if let reason = BackgroundWork.shared.reason {
                Text(reason).font(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center).padding(.horizontal, 32).textSelection(.enabled)
            }
            Button("Cancel", role: .cancel) { studio.stopMaking() }.buttonStyle(.bordered)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func finished(_ urls: [URL]) -> some View {
        VStack(spacing: 16) {
            Image(systemName: "checkmark.circle.fill").font(.system(size: 54)).foregroundStyle(.green).accessibilityHidden(true)
            Text(urls.count == 1 ? "Your video is ready" : "Your \(urls.count) clips are ready").font(.title3.weight(.semibold))
            Button {
                saving = true
                Task {
                    do { try await VideoExporter.saveToPhotos(urls); saved = true; problem = nil } catch { problem = error.localizedDescription }
                    saving = false
                }
            } label: { Text(saved ? "Saved to Photos" : "Save to Photos").frame(maxWidth: 260) }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(saved || saving)
            Button { sharing = true } label: { Text("Share…").frame(maxWidth: 260) }.buttonStyle(.bordered).controlSize(.large)
            Button(copied ? "Caption Copied" : "Copy a Caption", systemImage: "doc.on.doc") {
                UIPasteboard.general.string = studio.board?.caption
                copied = true
            }
            .font(.subheadline).padding(.top, 4)
            if let problem { Text(problem).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center) }
            Text(VideoExporter.lastSpeed).font(.caption2).foregroundStyle(.secondary).multilineTextAlignment(.center).textSelection(.enabled)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $sharing) { ShareSheet(urls: urls) {} }
    }
}

struct AboutView: View {
    let studio: StudioModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    FeedbackButton(studio: studio)
                    ShareAppButton()
                } footer: { Text("Version \(Support.version)") }
                Section {
                    NavigationLink { PrivacyView() } label: { Label("Privacy Policy", systemImage: "hand.raised") }
                } footer: { Text("GPX files, images and videos stay on this phone, unless you share them.") }
                Section("Maps") { Text("Maps by Apple Maps. Borders, countries and place names by Natural Earth, which are rough near some borders and don't take sides on disputed ones.") }
                Section("3D Landscape") {
                    Text("""
                    Terrain Tiles by Mapzen, from these sources:
                    ArcticDEM terrain data: DEM(s) were created from DigitalGlobe, Inc., imagery and funded under National Science Foundation awards 1043681, 1559691, and 1542736.
                    Australia terrain data © Commonwealth of Australia (Geoscience Australia) 2017.
                    Austria terrain data © offene Daten Österreichs – Digitales Geländemodell (DGM) Österreich.
                    Canada terrain data contains information licensed under the Open Government Licence – Canada.
                    Europe terrain data produced using Copernicus data and information funded by the European Union – EU-DEM layers.
                    Global ETOPO1 terrain data: U.S. National Oceanic and Atmospheric Administration.
                    Mexico terrain data source: INEGI, Continental relief, 2016.
                    New Zealand terrain data Copyright 2011 Crown copyright (c) Land Information New Zealand and the New Zealand Government (All rights reserved).
                    Norway terrain data © Kartverket.
                    United Kingdom terrain data © Environment Agency copyright and/or database right 2015. All rights reserved.
                    United States 3DEP (formerly NED) and global GMTED2010 and SRTM terrain data courtesy of the U.S. Geological Survey.
                    """)
                    .font(.footnote)
                }
            }
            .navigationTitle("About")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

/// The privacy policy, from the same file that's published with the app.
struct PrivacyView: View {
    private struct Part: Identifiable {
        let id: Int
        var title = ""
        var text: [String] = []
    }

    private static let parts: [Part] = {
        guard let url = Bundle.main.url(forResource: "PRIVACY", withExtension: "md"), let all = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        var out = [Part(id: 0)]
        for block in all.components(separatedBy: "\n\n") {
            let block = block.trimmingCharacters(in: .whitespacesAndNewlines)
            if block.hasPrefix("## ") {
                out.append(Part(id: out.count, title: String(block.dropFirst(3))))
            } else if !block.isEmpty, !block.hasPrefix("# ") {
                out[out.count - 1].text.append(block.replacingOccurrences(of: "\n", with: " "))
            }
        }
        return out
    }()

    var body: some View {
        Form {
            if Self.parts.isEmpty { Link("Read the Privacy Policy", destination: Support.privacy) }
            ForEach(Self.parts) { part in
                Section {
                    ForEach(part.text, id: \.self) { Text(LocalizedStringKey($0)) }
                } header: { if !part.title.isEmpty { Text(part.title) } }
            }
        }
        .navigationTitle("Privacy Policy")
        .navigationBarTitleDisplayMode(.inline)
    }
}
