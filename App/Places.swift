import MapKit
import SwiftUI

struct Place {
    var name: String
    var lat, lon: Double
}

/// What new points follow roads or trails with.
enum Travel: String, CaseIterable {
    case walking, car, bike

    var title: String {
        switch self {
        case .walking: "Walking"
        case .car: "Car"
        case .bike: "Bike"
        }
    }

    var type: MKDirectionsTransportType {
        switch self {
        case .walking: .walking
        case .car: .automobile
        case .bike: .cycling
        }
    }

    var way: String {
        switch self {
        case .walking: "walking route"
        case .car: "road"
        case .bike: "cycling route"
        }
    }
}

/// The way from one point to another, from Apple Maps.
@MainActor
enum Directions {
    static func path(from a: (lat: Double, lon: Double), to b: (lat: Double, lon: Double), by travel: Travel) async throws -> [(lat: Double, lon: Double)] {
        var pause = 5.0
        while true {
            let request = MKDirections.Request()
            request.source = item(a)
            request.destination = item(b)
            request.transportType = travel.type
            do {
                let answer = try await MKDirections(request: request).calculate()
                guard let line = answer.routes.first?.polyline, line.pointCount > 0 else { throw MKError(.directionsNotFound) }
                return UnsafeMutableBufferPointer(start: line.points(), count: line.pointCount).map { ($0.coordinate.latitude, $0.coordinate.longitude) }
            } catch let error as MKError where error.code == .loadingThrottled && pause < 60 {
                // Too many in a minute: it works again after a while.
                try await Task.sleep(for: .seconds(pause))
                pause *= 2
            }
        }
    }

    static func explain(_ error: Error, by travel: Travel) -> String {
        switch (error as? MKError)?.code {
        case .directionsNotFound, .placemarkNotFound: "No \(travel.way) found there, so it's a straight line."
        default: "Couldn't reach Apple Maps, so it's a straight line."
        }
    }

    private static func item(_ c: (lat: Double, lon: Double)) -> MKMapItem {
        MKMapItem(placemark: MKPlacemark(coordinate: CLLocationCoordinate2D(latitude: c.lat, longitude: c.lon)))
    }
}

/// Finds places while someone types.
@MainActor
final class PlaceSearch: NSObject, ObservableObject, MKLocalSearchCompleterDelegate {
    @Published private(set) var results: [MKLocalSearchCompletion] = []
    @Published private(set) var problem: String?
    @Published private(set) var isBusy = false
    @Published var text = "" { didSet { if text != oldValue { search() } } }
    private let completer = MKLocalSearchCompleter()

    override init() {
        super.init()
        completer.resultTypes = [.address, .pointOfInterest, .physicalFeature]
        completer.delegate = self
    }

    private func search() {
        problem = nil
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if query.isEmpty { completer.cancel(); results = [] }
        completer.queryFragment = query
    }

    nonisolated func completerDidUpdateResults(_ completer: MKLocalSearchCompleter) {
        MainActor.assumeIsolated {
            results = text.isEmpty ? [] : self.completer.results
            problem = nil
        }
    }

    nonisolated func completer(_ completer: MKLocalSearchCompleter, didFailWithError error: any Error) {
        let nothing = (error as? MKError)?.code == .placemarkNotFound
        MainActor.assumeIsolated {
            results = []
            problem = nothing ? nil : "Couldn't search. Check your internet connection."
        }
    }

    func find(_ c: MKLocalSearchCompletion) async -> Place? {
        guard !isBusy else { return nil }
        isBusy = true
        defer { isBusy = false }
        do {
            guard let item = try await MKLocalSearch(request: MKLocalSearch.Request(completion: c)).start().mapItems.first else {
                problem = "Couldn't find where that is."
                return nil
            }
            let at = item.placemark.coordinate
            return Place(name: item.name ?? c.title, lat: at.latitude, lon: at.longitude)
        } catch {
            problem = "Couldn't find where that is. Check your internet connection."
            return nil
        }
    }
}

/// Adds a place to the route by its name.
struct PlaceSearchView: View {
    let add: (Place) -> Void
    @StateObject private var search = PlaceSearch()
    @State private var isTyping = true
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if let problem = search.problem { Text(problem).foregroundStyle(.secondary) }
                ForEach(search.results, id: \.self) { r in
                    Button { choose(r) } label: {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(r.title).foregroundStyle(Color.primary)
                            if !r.subtitle.isEmpty { Text(r.subtitle).font(.subheadline).foregroundStyle(.secondary) }
                        }
                    }
                    .disabled(search.isBusy)
                }
            }
            .overlay { if search.isBusy { ProgressView() } }
            .searchable(text: $search.text, isPresented: $isTyping, placement: .navigationBarDrawer(displayMode: .always), prompt: "City, address or sight")
            .autocorrectionDisabled()
            .navigationTitle("Add a Place")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }

    private func choose(_ r: MKLocalSearchCompletion) {
        Task {
            guard let place = await search.find(r) else { return }
            add(place)
            dismiss()
        }
    }
}
