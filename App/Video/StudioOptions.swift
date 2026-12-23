import PhotosUI
import SwiftUI

/// The controls of one tab.
struct StudioOptions: View {
    @ObservedObject var studio: StudioModel
    let tab: StudioView.Tab
    let board: Storyboard
    @ObservedObject private var connection = Connection.shared
    @State private var photo: PhotosPickerItem?
    @State private var pickingFile = false
    @State private var addingCountry = false
    @State private var openLeg: UInt32?
    @State private var lookWaiting: LookWaiting?
    @State private var resetting = false

    private struct LookWaiting {
        let look: VideoPreset
        /// What was changed by hand, and would be changed again.
        let changes: [String]
    }

    init(studio: StudioModel, tab: StudioView.Tab, board: Storyboard) {
        self.studio = studio
        self.tab = tab
        self.board = board
    }

    private var s: VideoSettings { studio.settings }
    private var route: Route { board.route }

    var body: some View {
        Form {
            switch tab {
            case .looks: looks
            case .story: story
            case .map: map
            case .camera: camera
            case .speed: speed
            case .traveller: traveller
            case .line: line
            case .pins: pins
            case .text: text
            case .format: format
            }
        }
        .contentMargins(.top, 6, for: .scrollContent)
        .sheet(isPresented: $addingCountry) { CountryPicker(studio: studio) }
        .sheet(isPresented: $pickingFile) {
            DocumentPicker(types: [.png, .jpeg, .heic, .image]) { url in
                pickingFile = false
                if let url { studio.setSticker(try? Data(contentsOf: url)) }
            }
            .ignoresSafeArea()
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                studio.setSticker(try? await item.loadTransferable(type: Data.self))
                photo = nil
            }
        }
    }

    // MARK: Building blocks

    private func pick<T: Titled>(_ title: String, _ path: WritableKeyPath<VideoSettings, T>, segmented: Bool = false) -> some View {
        Picker(title, selection: $studio.settings[dynamicMember: path]) {
            ForEach(T.allCases, id: \.self) { Text($0.title).tag($0) }
        }
    }

    private func toggle(_ title: String, _ path: WritableKeyPath<VideoSettings, Bool>) -> some View {
        Toggle(title, isOn: $studio.settings[dynamicMember: path])
    }

    private func color(_ title: String, _ path: WritableKeyPath<VideoSettings, RGB>) -> some View {
        ColorPicker(title, selection: $studio.settings[dynamicMember: path].color, supportsOpacity: false)
    }

    private func slide(_ title: String, _ path: WritableKeyPath<VideoSettings, Double>, _ range: ClosedRange<Double>, step: Double,
                       _ show: @escaping (Double) -> String) -> some View {
        ValueSlider(title: title, value: $studio.settings[dynamicMember: path], range: range, step: step, show: show)
    }

    private static func percent(_ v: Double) -> String { "\(Int((v * 100).rounded())) %" }
    private static func seconds(_ v: Double) -> String { v < 10 ? String(format: "%.1f s", v) : "\(Int(v.rounded())) s" }
    private static func times(_ v: Double) -> String { String(format: "%.1f×", v) }

    // MARK: Tabs

    @ViewBuilder private var looks: some View {
        Section {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 98), spacing: 10)], spacing: 10) {
                ForEach(VideoPreset.allCases, id: \.self) { p in
                    Button {
                        let changes = p.replaces(s, since: studio.look)
                        if changes.isEmpty { studio.apply(p) } else { lookWaiting = .init(look: p, changes: changes) }
                    } label: {
                        VStack(spacing: 8) {
                            Image(systemName: p.symbol).font(.system(size: 24)).frame(height: 30).accessibilityHidden(true)
                            Text(p.title).font(.footnote.weight(.medium)).multilineTextAlignment(.center)
                        }
                        .frame(maxWidth: .infinity, minHeight: 86)
                        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 14))
                    }
                    .buttonStyle(.plain)
                }
            }
            .alert("Replace Your Changes?", isPresented: Binding(get: { lookWaiting != nil }, set: { if !$0 { lookWaiting = nil } }), presenting: lookWaiting) { w in
                Button("Use \(w.look.title)", role: .destructive) { studio.apply(w.look) }
                Button("Cancel", role: .cancel) {}
            } message: { w in Text("This look changes what you set yourself: \(Self.list(w.changes)).") }
            .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
        } footer: {
            Text("A starting point: each sets the map, colours, camera and text. Your title and format stay, and everything can still be changed.")
        }
        Section {
            Button("Reset All Options", role: .destructive) { resetting = true }
                .confirmationDialog("Reset all options?", isPresented: $resetting, titleVisibility: .visible) {
                    Button("Reset All Options", role: .destructive) { studio.resetAll() }
                } message: { Text("Every tab goes back to how it is in a new project, with the times, models, pins and names you gave to single stretches and points. The route stays. You can undo this.") }
        }
    }

    /// The first few of them.
    private static func list(_ names: [String]) -> String {
        let shown = names.count > 6 ? names.prefix(5) + ["\(names.count - 5) more"] : names
        return shown.count < 2 ? shown.joined() : shown.dropLast().joined(separator: ", ") + " and " + shown.last!
    }

    @ViewBuilder private var story: some View {
        Section {
            toggle("Light Up Countries", \.fillCountries)
            if s.fillCountries { color("Colour", \.fillColor) }
            toggle("Flag at Every Border", \.countryCards)
            toggle("Count Countries", \.showCountries)
            if route.hasTimes { toggle("Count Days", \.showDay) }
        } header: { Text("Along the Way") }
        Section {
            toggle("Show at the Start", \.openingTotals)
            toggle("Show at the End", \.showSummary)
            ForEach(TripTotal.allCases, id: \.self) { t in
                if let total = board.total(t) {
                    Toggle(isOn: Binding(get: { s.totals.contains(t) }, set: { on in
                        var chosen = Set(s.totals)
                        if on { chosen.insert(t) } else { chosen.remove(t) }
                        studio.settings.totals = TripTotal.allCases.filter(chosen.contains)
                    })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title)
                            Text(total.value).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                }
            }
        } header: { Text("The Big Numbers") } footer: { Text("At the start they make people stop scrolling. They need an opening of at least 1 second, under Speed.") }
        Section { toggle("Turn the Earth at the End", \.endTurn) }
        Section {
            ForEach(studio.journey.visits, id: \.country) { v in
                if v.isAdded {
                    HStack {
                        Text("\(v.flag) \(studio.countryName(v.name, v.code))")
                        Spacer()
                        Button("Remove", role: .destructive) { studio.choices.addedCountries.remove(v.name) }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove \(studio.countryName(v.name, v.code))")
                    }
                } else {
                    Toggle("\(v.flag) \(studio.countryName(v.name, v.code))", isOn: Binding(get: { !studio.choices.hiddenCountries.contains(v.name) }, set: { on in
                        if on { studio.choices.hiddenCountries.remove(v.name) } else { studio.choices.hiddenCountries.insert(v.name) }
                    }))
                }
            }
            Button("Add a Country", systemImage: "plus") { addingCountry = true }
        } header: { Text("Countries You Visited") } footer: { Text("A country counts when your file has a place or a recorded point in it. Flying over it, or a line drawn across it, doesn't count. Turn off any you didn't visit. One you add appears where the route comes closest to it.") }
    }

    @ViewBuilder private var map: some View {
        Section {
            pick("Map", \.mapStyle)
            if s.mapStyle != .satellite { toggle("Dark Map", \.dark) }
        } footer: {
            if s.mapStyle == .hybrid || s.mapStyle == .standard || s.mapStyle == .muted {
                Text("This map has Apple's own labels. They can't be turned off; choose Satellite for a map without any.")
            }
        }
        Section {
            pick("Borders", \.borders)
            if s.borders != .none { color("Border Colour", \.borderColor) }
            toggle("Country Names", \.countryNames)
            toggle("Major City Names", \.cityNames)
            if s.countryNames || s.cityNames { slide("Name Size", \.placeNameSize, 0.5...2, step: 0.05, Self.percent) }
            if studio.hasLocalNames { toggle("Names in \(Self.language)", \.localNames) }
        } footer: {
            if studio.hasLocalNames { Text("Writes countries and cities the way your phone's language does, instead of in English. Apple's own labels follow the phone either way.") }
        }
        Section {
            toggle("Round Earth", \.globe)
            pick("Sky", \.sky)
            if s.sky == .night { toggle("Stars", \.stars) }
        } footer: { Text("Far out, the Earth is a ball with sky around it. Night darkens the map a little too.") }
        Section {
            toggle("3D Landscape", \.terrain)
            if s.terrain { slide("Height of Hills", \.terrainScale, 0.5...4, step: 0.1, Self.times) }
        } footer: { Text("Real mountains and valleys, for routes seen from close by. Takes longer to load.") }
        Section {
            Toggle("Wi‑Fi Only", isOn: $connection.wifiOnly)
        } footer: { Text("Loads no new maps for the preview or a video on mobile data or a hotspot. The map for editing points still uses mobile data.") }
        MapCacheSection()
    }

    /// The phone's language, in English like the rest of the app.
    private static var language: String {
        let code = Locale.preferredLanguages.first.flatMap { Locale(identifier: $0).language.languageCode?.identifier }
        return code.flatMap { Locale(identifier: "en_GB").localizedString(forLanguageCode: $0) } ?? "the Phone's Language"
    }

    @ViewBuilder private var camera: some View {
        Section {
            pick("Camera", \.camera)
            if s.camera == .follow {
                Toggle("Turn with the Route", isOn: Binding(get: { !s.northUp }, set: { studio.settings.northUp = !$0 }))
            }
        } footer: {
            if s.camera == .follow { Text(s.northUp ? "North is always up." : "The map turns so that you always travel up the screen. Turn this off to keep north up.") }
        }
        Section {
            // By powers of two, so in and out feel the same.
            ValueSlider(title: "Zoom", value: Binding(get: { log2(s.zoom) }, set: { studio.settings.zoom = pow(2, $0) }), range: -2...4, step: 0.1) { Self.times(pow(2, $0)) }
            if s.camera != .overview { toggle("Closer on Short Stretches", \.autoZoom) }
            slide("Tilt", \.tilt, 0...75, step: 1) { "\(Int($0))°" }
            slide("Rotation", \.rotation, -180...180, step: 5) { "\(Int($0))°" }
            if s.camera != .overview { slide("Smoothness", \.smoothness, 0...1, step: 0.05, Self.percent) }
        } footer: { Text("A single stretch can have its own zoom, under Speed.") }
    }

    @ViewBuilder private var speed: some View {
        Section {
            slide("Travel Time", \.travel, 3...180, step: 1, Self.seconds)
            pick("Speed", \.timing)
            slide("Pause at Stops", \.stopHold, 0...5, step: 0.05) { String(format: "%.2f s", $0) }
            slide("Opening", \.intro, 0...8, step: 0.5, Self.seconds)
            slide("Ending", \.outro, 0...10, step: 0.5, Self.seconds)
        } footer: {
            Text(board.timesMissing ? "This file has no usable times, so As Recorded can't be used." : "The whole video is \(Int(board.duration.rounded())) seconds.")
        }
        if route.legs.contains(where: \.isGap) {
            Section { toggle("Travel Between Tracks", \.joinGaps) } footer: { Text("Off jumps from the end of one track to the start of the next.") }
        }
        Section {
            ForEach(Array(route.legs.enumerated()), id: \.element.id) { i, leg in legRow(i, leg) }
        } header: { Text("Each Stretch") } footer: {
            Text("Give a stretch its own time, zoom or model. The others keep theirs.")
        }
        if !studio.choices.legs.isEmpty {
            Section { Button("Reset All Stretches", role: .destructive) { studio.choices.legs = [:] } }
        }
    }

    @ViewBuilder private func legRow(_ i: Int, _ leg: RouteLeg) -> some View {
        let own = studio.leg(leg.id), changed = own.wrappedValue != .init()
        DisclosureGroup(isExpanded: Binding(get: { openLeg == leg.id }, set: { openLeg = $0 ? leg.id : nil; if $0 { studio.showLeg(i) } })) {
            ValueSlider(title: "Time", value: Binding(get: { own.wrappedValue.seconds ?? (board.legTimes.indices.contains(i) ? board.legTimes[i] : 1) },
                                                     set: { own.wrappedValue.seconds = $0 }), range: 0.2...20, step: 0.1, show: Self.seconds)
            ValueSlider(title: "Zoom", value: Binding(get: { log2(own.wrappedValue.zoom) }, set: { own.wrappedValue.zoom = abs($0) < 0.05 ? 1 : pow(2, $0) }),
                        range: -2...3, step: 0.1) { Self.times(pow(2, $0)) }
            Picker("Model", selection: own.model) {
                Text("As Chosen").tag(ModelKind?.none)
                ForEach(ModelKind.allCases, id: \.self) { Text($0.title).tag(ModelKind?.some($0)) }
            }
            if changed { Button("Reset") { own.wrappedValue = .init() } }
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(leg.title.isEmpty ? "Stretch \(i + 1)" : leg.title).lineLimit(2)
                    Text(VideoText.distance(leg.metres, miles: s.miles)).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(board.legTimes.indices.contains(i) ? Self.seconds(board.legTimes[i]) : "").monospacedDigit()
                    .foregroundStyle(changed ? Color.accentColor : Color.secondary)
            }
        }
    }

    @ViewBuilder private var traveller: some View {
        Section {
            pick("Show", \.marker)
            if s.marker != .none { slide("Size", \.markerSize, 0.3...4, step: 0.05, Self.percent) }
            if s.marker == .model || s.marker == .dot { color("Colour", \.markerColor) }
        }
        switch s.marker {
        case .model:
            Section {
                toggle("Guess the Transport", \.automaticModel)
                toggle("Never Show a Plane", \.overland).disabled(!s.automaticModel)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 76), spacing: 8)], spacing: 8) {
                    ForEach(ModelKind.allCases, id: \.self) { k in
                        let chosen = !s.automaticModel && s.model == k
                        Button {
                            var s = studio.settings
                            s.model = k
                            s.automaticModel = false
                            studio.settings = s
                        } label: {
                            VStack(spacing: 3) {
                                ModelPicture(kind: k, color: s.markerColor).frame(height: 50).accessibilityHidden(true)
                                Text(k.title).font(.caption2).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .padding(6)
                            .frame(maxWidth: .infinity)
                            .background(chosen ? Color.accentColor.opacity(0.18) : Color(.tertiarySystemFill), in: .rect(cornerRadius: 12))
                            .overlay { if chosen { RoundedRectangle(cornerRadius: 12).strokeBorder(Color.accentColor, lineWidth: 2) } }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(chosen ? .isSelected : [])
                    }
                }
                .listRowInsets(EdgeInsets(top: 10, leading: 10, bottom: 10, trailing: 10))
            } header: { Text("Transport") } footer: {
                Text(s.automaticModel ? "Each stretch gets a model by its distance and speed. Turn this off, or tap a model, to use one model for the whole trip."
                    + (s.overland ? " Long stretches go by car, bus or train and sea crossings by ship, and flights count as 0." : "")
                    : "The whole trip uses the \(s.model.title) model, and nothing is guessed. A stretch can still have its own, under Speed.")
            }
            if studio.choices.ownModels > 0 {
                Section {
                    Button("Clear Models Set by Hand") { studio.choices.clearModels() }
                } footer: { Text("\(studio.choices.ownModels) of the stretches have their own model. Their times and zooms stay.") }
            }
        case .emoji:
            Section {
                TextField("Emoji", text: Binding(get: { s.emoji }, set: { new in
                    // Whatever was typed last.
                    if let c = new.last { studio.settings.emoji = String(c) }
                }))
                .font(.largeTitle)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 14) {
                        ForEach(["✈️", "🚗", "🚐", "🚆", "🛵", "🚲", "🥾", "🎒", "🏃", "⛵️", "🚢", "🚀", "📍", "❤️", "⭐️"], id: \.self) { e in
                            Button(e) { studio.settings.emoji = e }.font(.largeTitle).buttonStyle(.plain)
                        }
                    }
                }
                toggle("Turn with the Route", \.markerTurns)
            }
        case .image:
            Section {
                if let image = studio.sticker {
                    Image(uiImage: image).resizable().aspectRatio(contentMode: .fit).frame(maxWidth: .infinity, maxHeight: 90)
                        .accessibilityLabel("Your image")
                }
                PhotosPicker(selection: $photo, matching: .images, preferredItemEncoding: .current) { Label("Choose from Photos", systemImage: "photo") }
                Button("Choose from Files", systemImage: "folder") { pickingFile = true }
                Toggle("Lie Flat on the Map", isOn: $studio.settings.imageLies)
                toggle("Turn with the Route", \.markerTurns)
            } footer: { Text("JPEG or PNG. See-through parts of a PNG stay see-through. For turning, the top of the image points ahead.") }
        case .dot, .none: EmptyView()
        }
    }

    @ViewBuilder private var line: some View {
        Section {
            pick("Colour By", \.lineColoring)
            color("Line Colour", \.lineColor)
            slide("Thickness", \.lineWidth, 0...4, step: 0.1, Self.percent)
            toggle("Outline", \.lineOutline)
            toggle("Show the Route Ahead", \.showAhead)
            toggle("Flights in an Arc", \.flightArcs)
        }
        Section {
            ValueSlider(title: "Start", value: Binding(get: { studio.choices.from }, set: { studio.choices.from = min($0, studio.choices.to - 0.005) }), range: 0...1, step: 0.005, show: Self.percent)
            ValueSlider(title: "End", value: Binding(get: { studio.choices.to }, set: { studio.choices.to = max($0, studio.choices.from + 0.005) }), range: 0...1, step: 0.005, show: Self.percent)
        } header: { Text("Part of the Route") } footer: { Text("Leaves out the beginning or the end in the video, such as where you live. The file isn't changed.") }
        let lists = studio.tracks
        if lists.count > 1 {
            Section("Tracks in the Video") {
                ForEach(lists, id: \.index) { l in
                    Toggle(l.title, isOn: Binding(get: { !studio.choices.hiddenLists.contains(l.index) }, set: { on in
                        if on { studio.choices.hiddenLists.remove(l.index) } else { studio.choices.hiddenLists.insert(l.index) }
                    }))
                }
            }
        }
    }

    /// Pin, dot and so on, or nothing at all, as one choice.
    private var pointMark: Binding<VideoSettings.PinStyle?> {
        Binding(get: { s.pins == .none ? nil : s.pinStyle }, set: { new in
            var s = studio.settings
            if let new { s.pinStyle = new; if s.pins == .none { s.pins = .named } } else { s.pins = .none }
            studio.settings = s
        })
    }

    @ViewBuilder private var pins: some View {
        Section {
            Picker("At Each Point", selection: pointMark) {
                Text("Nothing").tag(VideoSettings.PinStyle?.none)
                Text("Pin").tag(VideoSettings.PinStyle?.some(.pin))
                Text("Dot").tag(VideoSettings.PinStyle?.some(.dot))
                Text("Flag").tag(VideoSettings.PinStyle?.some(.flag))
                Text("Number").tag(VideoSettings.PinStyle?.some(.number))
            }
            if s.pins != .none {
                Picker("Points", selection: $studio.settings.pins) {
                    Text("Named Places").tag(VideoSettings.Pins.named)
                    Text("Every Point").tag(VideoSettings.Pins.every)
                    Text("By Distance").tag(VideoSettings.Pins.distance)
                }
                if s.pins == .distance { slide("Every", \.pinDistance, 0.5...1000, step: 0.5) { String(format: "%g ", $0) + (s.miles ? "mi" : "km") } }
                color("Colour", \.pinColor)
                slide("Size", \.pinSize, 0.3...3, step: 0.05, Self.percent)
                toggle("Drop into Place", \.pinDrop)
                toggle("Stay After Passing", \.pinsStay)
            }
        }
        Section {
            pick("Names", \.names)
            if s.names != .never {
                pick("Place", \.namePlace)
                pick("Below the Name", \.nameDetail)
                slide("Name Size", \.nameSize, 0.5...2.5, step: 0.05, Self.percent)
                if s.pins == .every { toggle("Number Points Without a Name", \.numberUnnamed) }
            }
        }
        if s.pins != .distance {
            Section {
                Label("Tap a name to change it in the video.", systemImage: "character.cursor.ibeam")
                    .font(.subheadline).foregroundStyle(.secondary)
                ForEach(namable, id: \.self) { i in
                    let p = route.points[i]
                    HStack(spacing: 8) {
                        PointNameField(studio: studio, point: p, placeholder: p.fileName ?? (i == 0 ? "Start" : i == route.points.count - 1 ? "Finish" : "Point \(i + 1)"))
                        Picker("Marker", selection: studio.mark(p.id)) {
                            Text("As Above").tag(RouteChoices.StopMark?.none)
                            Text("Pin").tag(RouteChoices.StopMark?.some(.pin))
                            Text("Dot").tag(RouteChoices.StopMark?.some(.dot))
                            Text("Nothing").tag(RouteChoices.StopMark?.some(.nothing))
                        }
                        .labelsHidden().fixedSize()
                    }
                }
            } header: { Text("Point Names and Markers") } footer: {
                Text("The arrow, or leaving a name empty, brings back the one from the file."
                    + (namable.count < route.points.count ? " This route has \(VideoText.count(route.points.count)) points, so only those with a name and the two ends are listed. Name others in the GPX Editor." : ""))
            }
        }
    }

    /// All points of a trip; of a recording with thousands, those that matter.
    private var namable: [Int] {
        guard route.points.count > 400 else { return Array(route.points.indices) }
        return Set(route.stops + [0, route.points.count - 1]).sorted()
    }

    @ViewBuilder private var text: some View {
        Section {
            pick("Font", \.font)
            pick("Style", \.textLook)
        }
        Section {
            toggle("Title", \.showTitle)
            if s.showTitle {
                TextField("Title", text: $studio.settings.title)
                TextField("Second Line", text: $studio.settings.subtitle)
            }
        } footer: { Text("Shown during the opening and the ending.") }
        Section {
            toggle("Distance", \.showDistance)
            if route.hasTimes { toggle("Date", \.showDate); toggle("Speed", \.showSpeed) }
            if route.hasElevations { toggle("Elevation", \.showElevation) }
            toggle("Progress Bar", \.showProgress)
            pick("Place", \.infoPlace)
            slide("Size", \.infoSize, 0.5...1.8, step: 0.05, Self.percent)
            toggle("Miles and Feet", \.miles)
        } header: { Text("Numbers") }
        Section {
            toggle("Elevation Profile", \.showProfile)
        } footer: {
            Text(route.hasElevations ? "The ups and downs of the whole route, filled in as you travel."
                : s.showProfile && studio.heightsMissing ? "Your file has no elevations, and the heights of the land couldn't be loaded. They come by themselves once there's a connection."
                : "The ups and downs of the whole route, filled in as you travel. Your file has no elevations, so the height of the land is looked up online.")
        }
        Section {
            Button("Hide All Text", systemImage: "eye.slash") {
                var s = studio.settings
                s.showTitle = false; s.showDistance = false; s.showDate = false; s.showSpeed = false; s.showElevation = false
                s.showProfile = false; s.showProgress = false; s.showSummary = false; s.names = .never
                studio.settings = s
            }
        } footer: { Text("For adding your own text later. Only Apple's small Maps logo stays, which Apple asks for.") }
    }

    @ViewBuilder private var format: some View {
        MapDetailSection(studio: studio)
        Section {
            pick("Shape", \.aspect)
            // The fast kind has a size and speed of its own.
            if !s.previewMap {
                Picker("Resolution", selection: $studio.settings.resolution) {
                    Text("720p").tag(720)
                    Text("1080p").tag(1080)
                    Text("1440p").tag(1440)
                    Text("4K").tag(2160)
                }
                LabeledContent("Frames per Second") {
                    Picker("Frames per Second", selection: $studio.settings.fps) {
                        Text("30").tag(30)
                        Text("60").tag(60)
                    }
                    .pickerStyle(.segmented).labelsHidden().frame(width: 130)
                }
            }
            Picker("File Type", selection: $studio.settings.hevc) {
                Text("HEVC, Smaller").tag(true)
                Text("H.264, Works Everywhere").tag(false)
            }
            if s.aspect.ratio < 0.7 { toggle("Keep Text Clear of App Buttons", \.clearOfButtons) }
        } footer: { if !s.previewMap { Text("Instagram shows reels at 1080p and 30 frames per second.") } }
    }
}

struct ValueSlider: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let step: Double
    let show: (Double) -> String

    var body: some View {
        VStack(spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(show(value)).foregroundStyle(.secondary).monospacedDigit()
            }
            Slider(value: Binding(get: { min(max(value, range.lowerBound), range.upperBound) }, set: { value = $0 }), in: range, step: step)
                .accessibilityLabel(title)
                .accessibilityValue(show(value))
        }
    }
}

/// A name that's only taken over once it's finished: every change makes the video's route anew.
private struct PointNameField: View {
    let studio: StudioModel
    let point: RoutePoint
    let placeholder: String
    @State private var text: String
    @FocusState private var focused: Bool

    init(studio: StudioModel, point: RoutePoint, placeholder: String) {
        self.studio = studio
        self.point = point
        self.placeholder = placeholder
        _text = State(initialValue: point.name ?? "")
    }

    private var renamed: Bool { studio.choices.names[point.id] != nil }

    var body: some View {
        HStack(spacing: 6) {
            TextField(placeholder, text: $text)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit(finish)
                .onChange(of: focused) { _, now in if !now { finish() } }
                .onDisappear(perform: finish)
                // Undone, or changed in the other tab.
                .onChange(of: point.name) { _, new in if !focused { text = new ?? "" } }
            Button {
                if renamed, !focused { studio.rename(point, "") } else { focused = true }
            } label: {
                Image(systemName: renamed && !focused ? "arrow.uturn.backward" : "pencil")
                    .font(.system(size: 14, weight: .semibold)).frame(width: 30, height: 34).contentShape(.rect)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(renamed && !focused ? "Use the File's Name" : "Edit Name")
        }
        .padding(.leading, 10)
        .background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 9))
        .overlay { if focused { RoundedRectangle(cornerRadius: 9).strokeBorder(Color.accentColor, lineWidth: 1.5) } }
    }

    private func finish() {
        guard text != point.name ?? "" else { return }
        studio.rename(point, text)
        if text.trimmingCharacters(in: .whitespaces).isEmpty { text = point.fileName ?? "" }
    }
}

/// Whether a video is made quickly or as well as possible.
struct MapDetailSection: View {
    @ObservedObject var studio: StudioModel

    var body: some View {
        Section {
            Picker("Quality", selection: $studio.settings.previewMap) {
                Text("As in Preview").tag(true)
                Text("Full Quality").tag(false)
            }
        } footer: {
            VStack(alignment: .leading, spacing: 6) {
                Text("**As in Preview** is faster, but lower quality: 540p, 24 frames per second and rougher maps. When you're online, it spends up to a minute or so getting missing maps. It works offline too.")
                Text("**Full Quality** takes longer, but is higher quality: up to 4K and 60 frames per second, with every bit of map fetched first. Best for the video you'll post.")
            }
        }
    }
}

/// Chooses a country to count although the file doesn't show it.
private struct CountryPicker: View {
    let studio: StudioModel
    @State private var search = ""
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let all = studio.otherCountries
        let found = search.isEmpty ? all : all.filter { $0.name.localizedStandardContains(search) || studio.countryName($0.name, $0.code).localizedStandardContains(search) }
        NavigationStack {
            List {
                ForEach(found, id: \.name) { c in
                    Button("\(c.flag) \(studio.countryName(c.name, c.code))") {
                        studio.choices.hiddenCountries.remove(c.name)
                        studio.choices.addedCountries.insert(c.name)
                        dismiss()
                    }
                    .foregroundStyle(.primary)
                }
            }
            .searchable(text: $search, prompt: "Search Countries")
            .navigationTitle("Add a Country")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}

/// How much of the map is kept on the phone, and clearing it.
struct MapCacheSection: View {
    @State private var limit = MapCache.shared.limit
    @State private var used: Int?
    @State private var asking = false

    var body: some View {
        Section {
            Picker("Maximum Size", selection: $limit) {
                ForEach(MapCache.limits, id: \.self) { Text(Self.size($0 * 1_000_000)).tag($0) }
            }
            LabeledContent("Used", value: used.map(Self.size) ?? "…")
            Button("Clear Map Cache", role: .destructive) { asking = true }.disabled(used == 0)
        } header: { Text("Map Cache") } footer: {
            Text("Maps you've loaded stay on this phone for up to 30 days, so making a video of the same route again is quick. The oldest go first when it's full.")
        }
        .task { used = await MapCache.shared.used() }
        .onChange(of: limit) { _, new in Task { used = await MapCache.shared.setLimit(new) } }
        .confirmationDialog("Clear the map cache?", isPresented: $asking, titleVisibility: .visible) {
            Button("Clear Map Cache", role: .destructive) { Task { used = await MapCache.shared.clear() } }
        } message: { Text("Your routes and videos stay. Maps are downloaded again when they're needed.") }
    }

    private static func size(_ bytes: Int) -> String { ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file) }
}
