import SwiftUI

/// The main screen: the preview on top, always in sight, and every choice below it.
struct StudioView: View {
    @ObservedObject var studio: StudioModel
    let fileName: String
    /// There's a newer route on its way.
    let waiting: Bool
    let open: () -> Void
    let editPoints: () -> Void
    @State private var tab = Tab.looks
    @State private var making = false
    @State private var showingAbout = false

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
                    PreviewView(playback: studio.playback, studio: studio, board: board)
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
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Menu {
                Button("Open File…", systemImage: "folder", action: open)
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
            Button { studio.pause(); making = true } label: {
                Text("Make Video").font(.subheadline.weight(.semibold))
            }
            .buttonStyle(.borderedProminent).buttonBorderShape(.capsule)
            .disabled(studio.board == nil)
        }
        .padding(.horizontal, 16)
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

    init(playback: Playback, studio: StudioModel, board: Storyboard) {
        self.playback = playback
        self.studio = studio
        self.board = board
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
                if playback.loading, !connection.isBlocked {
                    ProgressView().controlSize(.small).tint(.white).padding(7).background(.black.opacity(0.35), in: .circle).padding(8)
                        .accessibilityLabel("Loading the map")
                }
            }
            .overlay(alignment: .bottom) {
                if playback.loading, connection.isBlocked {
                    Label("Waiting for Wi‑Fi to load maps", systemImage: "wifi.slash").font(.caption.weight(.medium))
                        .padding(.horizontal, 12).padding(.vertical, 7).background(.regularMaterial, in: .capsule).padding(8)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(.rect)
            .onTapGesture { studio.togglePlay() }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Preview of the video")
            HStack(spacing: 10) {
                Button { studio.togglePlay() } label: {
                    Image(systemName: playback.playing ? "pause.fill" : "play.fill").font(.system(size: 19)).frame(width: 44, height: 40).contentShape(.rect)
                }
                .accessibilityLabel(playback.playing ? "Pause" : "Play")
                Slider(value: Binding(get: { min(playback.time, board.duration) }, set: { studio.seek($0) }), in: 0...max(board.duration, 0.1))
                    .accessibilityLabel("Place in the video")
                Text("\(clock(playback.time)) / \(clock(board.duration))").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12)
    }

    private func clock(_ t: Double) -> String {
        let s = Int(t.rounded())
        return "\(s / 60):" + String(format: "%02d", s % 60)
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
            Button("Continue") { studio.make(inClips: inClips) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Making a video downloads a lot of map pictures. On mobile data or a hotspot, that can use up your allowance or cost extra.")
        }
        .interactiveDismissDisabled(working)
        .presentationDetents([.medium, .large])
    }

    private var working: Bool { if case .working = studio.making { true } else { false } }

    init(studio: StudioModel) { self.studio = studio }

    private func begin() {
        if connection.isMetered { warning = true } else { studio.make(inClips: inClips) }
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
                Button("Try Again", action: begin).buttonStyle(.borderedProminent).disabled(connection.isBlocked)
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
            } footer: {
                Text("Every frame gets its own full-quality map, so this can take a few minutes. Once the map has loaded, you can use other apps meanwhile.")
            }
            Section {
                Toggle("Wi‑Fi Only", isOn: $connection.wifiOnly)
            } footer: {
                if connection.isBlocked { Text("The phone isn't on Wi‑Fi. Connect to it, or turn this off to use mobile data.") }
            }
            Section {
                Button { begin() } label: { Text("Start").font(.headline).frame(maxWidth: .infinity) }.disabled(connection.isBlocked)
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
            if connection.isBlocked {
                Label("Waiting for Wi‑Fi", systemImage: "wifi.slash").font(.subheadline.weight(.semibold))
                if !connection.wifiOnly { Button("Use Mobile Data") { connection.agree() }.buttonStyle(.bordered) }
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
                Section("Your Files") {
                    Text("GPX files, images and videos stay on this phone. Maps for the places in your route are requested from Apple and, with 3D landscape on, heights of the land from an open collection on Amazon's servers.")
                }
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
