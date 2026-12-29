import SwiftUI

/// Moves, adds and removes points on a map.
struct PointEditorView: View {
    @ObservedObject var model: EditorModel
    let studio: StudioModel
    let project: ProjectModel
    @State private var showingList = false
    @State private var showingAbout = false
    @State private var searching = false
    @State private var editing: PointRef?
    /// How much of the map the controls at the bottom cover.
    @State private var covered: CGFloat = 0

    var body: some View {
        ZStack {
            MapView(model: model, covered: covered).ignoresSafeArea()
            VStack(spacing: 0) {
                topBar
                Spacer()
                bottom
                    .padding(.bottom, 8)
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { covered = $0 }
            }
            .padding(.horizontal, 12)
        }
        .sheet(isPresented: $showingAbout) { AboutView(studio: studio) }
        .sheet(isPresented: $showingList) { PointListView(model: model) }
        .sheet(isPresented: $searching) { PlaceSearchView { model.add($0) } }
        .sheet(item: $editing) { EditPointView(model: model, ref: $0) }
        .sheet(item: $model.export) { e in ShareSheet(urls: [e.url]) { model.exported() } }
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Menu {
                ProjectMenu(project: project)
                Divider()
                Button("Show Everything", systemImage: "arrow.up.left.and.arrow.down.right") { model.look(at: .everything) }
                Toggle("Satellite Map", systemImage: "globe", isOn: $model.satellite)
                Divider()
                Button("About", systemImage: "info.circle") { showingAbout = true }
            } label: {
                HStack(spacing: 6) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(model.fileName).font(.subheadline.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                        Text("\(model.document?.pointCount ?? 0) points").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                    Image(systemName: "chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .foregroundStyle(Color.primary)
                .padding(.horizontal, 14).frame(height: 48)
                .background(.regularMaterial, in: .rect(cornerRadius: 14))
            }
            .accessibilityIdentifier("file")
            Spacer(minLength: 0)
            HStack(spacing: 0) {
                icon("Undo", "arrow.uturn.backward") { model.undo() }
                    .disabled(model.editor?.undoLabel == nil)
                icon("Redo", "arrow.uturn.forward") { model.redo() }
                    .disabled(model.editor?.redoLabel == nil)
                icon("Share GPX", "square.and.arrow.up") { model.prepareExport() }
                    .disabled(!model.hasPoints)
            }
            .background(.regularMaterial, in: .rect(cornerRadius: 14))
        }
        .padding(.top, 6)
    }

    private func icon(_ title: String, _ symbol: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 18, weight: .medium)).frame(width: 46, height: 48).contentShape(.rect)
        }
        .accessibilityLabel(title)
    }

    @ViewBuilder private var bottom: some View {
        switch model.mode {
        case .adding: addingCard
        case .area:
            prompt("Drag across the map to select points", nil, button: "Cancel") { model.mode = .browse }
        case .rangeEnd:
            prompt("Tap the last point of the range", "Everything between is selected.", button: "Cancel") { model.mode = .browse }
        case .browse:
            switch model.selection {
            case .none: if model.hasPoints || !model.canAddToEnd { tools } else { firstCard }
            case .point: if let s = model.selectedPoint { pointCard(s.ref, s.point) }
            case .place: placeCard
            case .many(let m): manyCard(m.values.reduce(0) { $0 + $1.count })
            }
        }
    }

    private var tools: some View {
        HStack(spacing: 0) {
            action("Points", "list.bullet") { showingList = true }
            if model.canAddToEnd { action("Add", "plus") { model.addToEnd() } }
            action("Select Area", "rectangle.dashed") { model.mode = .area }
            action("Show All", "arrow.up.left.and.arrow.down.right") { model.look(at: .everything) }
        }
        .modifier(Card())
    }

    private var addingCard: some View {
        VStack(spacing: 10) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tap the map to add points").font(.headline)
                    Text(model.isFollowing ? "Finding the way…" : model.followNote
                         ?? (model.hasPoints ? "Drag the last one to adjust it." : "Start where your trip began."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                if model.isFollowing { ProgressView() }
                Button("Done") { model.mode = .browse }.buttonStyle(.borderedProminent)
            }
            Toggle("Follow Roads or Trails", isOn: $model.follows).font(.subheadline)
            if model.follows {
                Picker("Travelling by", selection: $model.travel) {
                    ForEach(Travel.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
            }
            Button { searching = true } label: { Label("Search for a Place", systemImage: "magnifyingglass").frame(maxWidth: .infinity) }
                .buttonStyle(.bordered)
        }
        .padding(8)
        .modifier(Card())
    }

    private var firstCard: some View {
        prompt("No points yet", "Tap them onto the map, one after another.", button: "Add Points") { model.addToEnd() }
    }

    private func pointCard(_ ref: PointRef, _ p: GPXPoint) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(model.title(of: ref)) {
                Text(PointText.coordinate(p)).monospacedDigit().accessibilityIdentifier("coordinate")
                Text(PointText.details(p))
            }
            HStack(spacing: 0) {
                action("Edit", "pencil") { editing = ref }
                    // Points are still being filled in, which moves this one along the list.
                    .disabled(model.isFollowing)
                if model.document?.lists[ref.list].isLine == true {
                    Menu {
                        Button("Add After This Point", systemImage: "arrow.right.to.line") { model.startAdding(after: true) }
                        Button("Add Before This Point", systemImage: "arrow.left.to.line") { model.startAdding(after: false) }
                    } label: { ActionLabel(title: "Add", symbol: "plus") }
                    action("Range", "arrow.left.and.right") { model.mode = .rangeEnd(ref) }
                }
                action("Delete", "trash", role: .destructive) { model.deleteSelected() }
            }
        }
        .modifier(Card())
    }

    private var placeCard: some View {
        HStack {
            Text("Add a point here?").font(.headline)
            Spacer()
            Button("Cancel") { model.selection = .none }.buttonStyle(.bordered)
            Button("Add Point") { model.addAtPlace() }.buttonStyle(.borderedProminent)
        }
        .padding(8)
        .modifier(Card())
    }

    private func manyCard(_ count: Int) -> some View {
        HStack {
            Text(count == 1 ? "1 point selected" : "\(count) points selected").font(.headline)
            Spacer()
            Button("Cancel") { model.selection = .none }.buttonStyle(.bordered)
            Button("Delete", role: .destructive) { model.deleteSelected() }.buttonStyle(.borderedProminent).tint(.red)
        }
        .padding(8)
        .modifier(Card())
    }

    private func prompt(_ title: String, _ detail: String?, button: String, _ action: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.headline)
                if let detail { Text(detail).font(.subheadline).foregroundStyle(.secondary) }
            }
            Spacer()
            Button(button, action: action).buttonStyle(.borderedProminent)
        }
        .padding(8)
        .modifier(Card())
    }

    private func header<Lines: View>(_ title: String, @ViewBuilder _ lines: () -> Lines) -> some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.headline).lineLimit(2)
                Group(content: lines).font(.subheadline).foregroundStyle(.secondary)
            }
            Spacer()
            Button { model.selection = .none } label: {
                Image(systemName: "xmark.circle.fill").font(.title2).symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
                    .frame(width: 44, height: 44, alignment: .topTrailing).contentShape(.rect)
            }
            .accessibilityLabel("Close")
        }
        .padding([.horizontal, .top], 8)
    }

    private func action(_ title: String, _ symbol: String, role: ButtonRole? = nil, _ f: @escaping () -> Void) -> some View {
        Button(role: role, action: f) { ActionLabel(title: title, symbol: symbol) }
            .tint(role == .destructive ? .red : nil)
    }
}

extension PointRef: Identifiable {
    var id: Self { self }
}

struct ActionLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).font(.system(size: 19, weight: .medium)).frame(height: 22)
                .accessibilityHidden(true)
            Text(title).font(.caption.weight(.medium)).lineLimit(1)
        }
        .frame(maxWidth: .infinity, minHeight: 52)
        .contentShape(.rect)
    }
}

struct Card: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(8).frame(maxWidth: 520).background(.regularMaterial, in: .rect(cornerRadius: 20))
    }
}

/// GPX times are UTC, so they're shown and edited in UTC.
enum PointText {
    static let utc = TimeZone(identifier: "UTC")!

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = utc
        f.dateStyle = .medium
        f.timeStyle = .short
        return f
    }()

    static func coordinate(_ p: GPXPoint) -> String {
        "\(NumberText.format(p.lat, decimals: 6)), \(NumberText.format(p.lon, decimals: 6))"
    }

    static func time(_ p: GPXPoint) -> String {
        guard !p.time.isNaN else { return "No time" }
        let s = formatter.string(from: Date(timeIntervalSince1970: p.time)) + " UTC"
        return p.flags.contains(.timeEstimated) ? s + " (estimated)" : s
    }

    static func details(_ p: GPXPoint) -> String {
        p.elevation.isNaN ? time(p) : "\(time(p)) · \(NumberText.format(p.elevation, decimals: 0)) m"
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let urls: [URL]
    let done: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let c = UIActivityViewController(activityItems: urls, applicationActivities: nil)
        c.completionWithItemsHandler = { _, completed, _, _ in if completed { done() } }
        return c
    }

    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
