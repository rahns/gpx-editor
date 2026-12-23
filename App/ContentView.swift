import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: EditorModel
    @State private var importing = false
    @State private var showingList = false
    @State private var editing: PointRef?

    var body: some View {
        ZStack {
            MapView(model: model).ignoresSafeArea()
            if model.document == nil {
                welcome
            } else {
                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottom
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 8)
            }
            if model.busy {
                ProgressView().controlSize(.large).padding(24).background(.regularMaterial, in: .rect(cornerRadius: 16))
            }
        }
        // `.item` as well: GPX has no system type, and some apps save it as plain data.
        .fileImporter(isPresented: $importing, allowedContentTypes: [UTType(filenameExtension: "gpx") ?? .xml, .xml, .item]) {
            switch $0 {
            case .success(let url): model.requestOpen(url)
            case .failure(let e): model.message = e.localizedDescription
            }
        }
        .sheet(isPresented: $showingList) { PointListView(model: model) }
        .sheet(item: $editing) { EditPointView(model: model, ref: $0) }
        .sheet(item: $model.export) { e in ShareSheet(url: e.url) { model.exported() } }
        .alert("GPX Editor", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") {}
        } message: { Text(model.message ?? "") }
        .confirmationDialog("Open another file?", isPresented: Binding(get: { model.fileWaiting != nil }, set: { if !$0 { model.fileWaiting = nil } }),
                            titleVisibility: .visible, presenting: model.fileWaiting) { url in
            Button("Discard Edits and Open", role: .destructive) { model.open(url) }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Your edits to \(model.fileName) haven't been exported and will be lost.") }
    }

    private var welcome: some View {
        VStack(spacing: 16) {
            Image(systemName: "point.topleft.down.to.point.bottomright.curvepath").font(.system(size: 44)).foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text("Open a GPX file to edit its points").font(.headline).multilineTextAlignment(.center)
            Button { importing = true } label: { Text("Open File").frame(minWidth: 160) }
                .buttonStyle(.borderedProminent).controlSize(.large)
            Text("Your original file is never changed.").font(.footnote).foregroundStyle(.secondary)
        }
        .padding(28)
        .background(.regularMaterial, in: .rect(cornerRadius: 24))
        .padding(32)
    }

    private var topBar: some View {
        HStack(spacing: 8) {
            Menu {
                Button("Open File…", systemImage: "folder") { importing = true }
                Button("Show Everything", systemImage: "arrow.up.left.and.arrow.down.right") { model.look(at: .everything) }
                Toggle("Satellite Map", systemImage: "globe", isOn: $model.satellite)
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
                icon("Export", "square.and.arrow.up") { model.prepareExport() }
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
        case .adding:
            prompt("Tap the map to add points", "Drag the last one to adjust it.", button: "Done") { model.mode = .browse }
        case .area:
            prompt("Drag across the map to select points", nil, button: "Cancel") { model.mode = .browse }
        case .rangeEnd:
            prompt("Tap the last point of the range", "Everything between is selected.", button: "Cancel") { model.mode = .browse }
        case .browse:
            switch model.selection {
            case .none: tools
            case .point: if let s = model.selectedPoint { pointCard(s.ref, s.point) }
            case .place: placeCard
            case .many(let m): manyCard(m.values.reduce(0) { $0 + $1.count })
            }
        }
    }

    private var tools: some View {
        HStack(spacing: 0) {
            action("Points", "list.bullet") { showingList = true }
            action("Select Area", "rectangle.dashed") { model.mode = .area }
            action("Show All", "arrow.up.left.and.arrow.down.right") { model.look(at: .everything) }
        }
        .modifier(Card())
    }

    private func pointCard(_ ref: PointRef, _ p: GPXPoint) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            header(model.title(of: ref)) {
                Text(PointText.coordinate(p)).monospacedDigit().accessibilityIdentifier("coordinate")
                Text(PointText.details(p))
            }
            HStack(spacing: 0) {
                action("Edit", "pencil") { editing = ref }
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
    let url: URL
    let done: () -> Void

    func makeUIViewController(context: Context) -> UIActivityViewController {
        let c = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        c.completionWithItemsHandler = { _, completed, _, _ in if completed { done() } }
        return c
    }

    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}
