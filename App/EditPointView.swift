import SwiftUI

struct EditPointView: View {
    @ObservedObject var model: EditorModel
    let ref: PointRef
    @Environment(\.dismiss) private var dismiss

    @State private var name: String
    @State private var lat: String
    @State private var lon: String
    @State private var elevation: String
    @State private var hasTime: Bool
    @State private var date: Date
    private let original: PointValues
    private let originalTexts: [String]
    private let originalDate: Date
    private let estimated: Bool

    init(model: EditorModel, ref: PointRef) {
        self.model = model
        self.ref = ref
        let p = model.editor?[ref] ?? GPXPoint(id: 0, lat: 0, lon: 0)
        let title = model.document?.name(of: p)
        original = PointValues(lat: p.lat, lon: p.lon, elevation: p.elevation, time: p.time, name: title)
        let texts = [NumberText.format(p.lat, decimals: 7), NumberText.format(p.lon, decimals: 7),
                     p.elevation.isNaN ? "" : NumberText.format(p.elevation, decimals: 1)]
        originalTexts = texts
        estimated = p.flags.contains(.timeEstimated)
        // A point without a time starts from its neighbour's, not from today.
        let near = model.neighbours(of: ref).first { !$0.time.isNaN }?.time
        originalDate = Date(timeIntervalSince1970: p.time.isNaN ? near ?? Date().timeIntervalSince1970 : p.time)
        _name = State(initialValue: title ?? "")
        _lat = State(initialValue: texts[0])
        _lon = State(initialValue: texts[1])
        _elevation = State(initialValue: texts[2])
        _hasTime = State(initialValue: !p.time.isNaN)
        _date = State(initialValue: originalDate)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Name") { TextField("None", text: $name).accessibilityIdentifier("name") }
                Section {
                    field("Latitude", $lat).onChange(of: lat) { _, new in splitPair(new) }
                    field("Longitude", $lon)
                    field("Elevation (m)", $elevation, prompt: "None")
                } header: { Text("Position") } footer: {
                    if let problem { Text(problem).foregroundStyle(.red) }
                    else { Text("You can paste a pair like “-8.65, 115.21” into Latitude.") }
                }
                Section {
                    Toggle("Has a Time", isOn: $hasTime)
                    if hasTime {
                        DatePicker("Time (UTC)", selection: $date).environment(\.timeZone, PointText.utc)
                    }
                } header: { Text("Time") } footer: {
                    if estimated { Text("Estimated from the points on either side. Changing it makes it exact.") }
                }
            }
            .navigationTitle("Edit Point")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { if let values { model.update(ref, values) }; dismiss() }.disabled(values == nil)
                }
            }
        }
    }

    private func field(_ title: String, _ text: Binding<String>, prompt: String = "") -> some View {
        LabeledContent(title) {
            TextField(title, text: text, prompt: Text(prompt))
                .multilineTextAlignment(.trailing)
                .keyboardType(.numbersAndPunctuation)
                .autocorrectionDisabled()
                .monospacedDigit()
        }
    }

    private func splitPair(_ s: String) {
        let parts = s.split(whereSeparator: { $0 == "," || $0 == " " })
        if parts.count == 2, Double(parts[0]) != nil, Double(parts[1]) != nil {
            lat = String(parts[0])
            lon = String(parts[1])
        }
    }

    /// Text that wasn't touched keeps the file's full precision.
    private func number(_ text: String, _ index: Int, _ before: Double) -> Double? {
        if text == originalTexts[index] { return before }
        return Double(text.trimmingCharacters(in: .whitespaces)).flatMap { $0.isFinite ? $0 : nil }
    }

    private var values: PointValues? {
        guard let la = number(lat, 0, original.lat), abs(la) <= 90,
              let lo = number(lon, 1, original.lon), abs(lo) <= 180 else { return nil }
        var ele = Double.nan
        if !elevation.trimmingCharacters(in: .whitespaces).isEmpty {
            guard let e = number(elevation, 2, original.elevation) else { return nil }
            ele = e
        }
        let time = !hasTime ? .nan : date == originalDate && !original.time.isNaN ? original.time : date.timeIntervalSince1970
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        return PointValues(lat: la, lon: lo, elevation: ele, time: time, name: title.isEmpty ? nil : title)
    }

    private var problem: String? {
        guard values == nil else { return nil }
        if number(lat, 0, original.lat).map({ abs($0) <= 90 }) != true { return "Latitude must be a number from -90 to 90." }
        if number(lon, 1, original.lon).map({ abs($0) <= 180 }) != true { return "Longitude must be a number from -180 to 180." }
        return "Elevation must be a number, or empty."
    }
}
