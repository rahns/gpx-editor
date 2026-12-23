import SwiftUI

struct PointListView: View {
    @ObservedObject var model: EditorModel
    @Environment(\.dismiss) private var dismiss
    @State private var list = 0
    @State private var search = ""

    private struct Row: Identifiable {
        let id: UInt32
        let index: Int
    }

    /// Lists with something of their own: waypoints that only repeat the track are left out.
    private var choices: [Int] {
        guard let lists = model.document?.lists else { return [] }
        return lists.indices.filter { lists[$0].points.contains { !$0.flags.contains(.linkedCopy) } }
    }

    private var rows: [Row] {
        guard let d = model.document, d.lists.indices.contains(list) else { return [] }
        let text = search.trimmingCharacters(in: .whitespaces)
        return d.lists[list].points.enumerated().compactMap { i, p in
            if p.flags.contains(.linkedCopy) { return nil }
            if !text.isEmpty {
                guard let name = d.name(of: p), name.localizedStandardContains(text) else { return nil }
            }
            return Row(id: p.id, index: i)
        }
    }

    var body: some View {
        NavigationStack {
            List {
                if choices.count > 1 {
                    Picker("Show", selection: $list) {
                        ForEach(choices, id: \.self) { Text(model.document?.lists[$0].title ?? "").tag($0) }
                    }
                }
                ForEach(rows) { row in
                    let ref = PointRef(list: list, index: row.index)
                    if let p = model.editor?[ref] {
                        Button {
                            model.mode = .browse
                            model.selection = .point(ref)
                            model.look(at: .point(lat: p.lat, lon: p.lon))
                            dismiss()
                        } label: {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(model.title(of: ref)).foregroundStyle(Color.primary)
                                Text(PointText.details(p)).font(.subheadline).foregroundStyle(.secondary)
                            }
                        }
                        .swipeActions {
                            Button("Delete", systemImage: "trash", role: .destructive) { model.delete([list: [row.index]]) }
                        }
                    }
                }
            }
            .searchable(text: $search, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search names")
            .navigationTitle("Points")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .onAppear { if !choices.contains(list) { list = choices.first ?? 0 } }
        }
    }
}
