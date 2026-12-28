import SwiftUI

extension Color {
    init(_ c: RGB) { self.init(.sRGB, red: c.red, green: c.green, blue: c.blue, opacity: 1) }
}

extension Binding where Value == RGB {
    var color: Binding<Color> {
        Binding<Color>(get: { Color(wrappedValue) }, set: { new in
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            if UIColor(new).getRed(&r, green: &g, blue: &b, alpha: &a) { wrappedValue = RGB(red: Double(r), green: Double(g), blue: Double(b)) }
        })
    }
}

/// Something to pick from a menu.
protocol Titled: Hashable, CaseIterable where AllCases: RandomAccessCollection {
    var title: String { get }
}

extension VideoSettings.Aspect: Titled {
    var title: String {
        switch self {
        case .reel: "9:16 Reel, Story, TikTok"
        case .portrait: "4:5 Instagram Post"
        case .classicPortrait: "3:4 Portrait"
        case .square: "1:1 Square"
        case .classic: "4:3 Classic"
        case .wide: "16:9 YouTube"
        case .cinema: "21:9 Cinema"
        }
    }
}

extension VideoSettings.MapStyle: Titled {
    var title: String {
        switch self {
        case .satellite: "Satellite"
        case .hybrid: "Satellite with Labels"
        case .standard: "Standard"
        case .muted: "Muted"
        }
    }
}

extension VideoSettings.Timing: Titled {
    var title: String {
        switch self {
        case .balanced: "Balanced"
        case .steady: "Same Speed Everywhere"
        case .recorded: "As Recorded"
        case .equalLegs: "Same Time per Stretch"
        }
    }

    var explanation: String {
        switch self {
        case .balanced: "Long stretches go faster than short ones, so short ones can be seen too."
        case .steady: "Every kilometre takes the same time, however many points there are."
        case .recorded: "Faster and slower as in the file, without the time spent standing still."
        case .equalLegs: "Every stretch between two points takes the same time, so it's slow where points are close together."
        }
    }
}

extension VideoSettings.CameraMode: Titled {
    var title: String {
        switch self {
        case .follow: "Follow"
        case .orbit: "Circle Around"
        case .overview: "Whole Route"
        }
    }
}

extension VideoSettings.Marker: Titled {
    var title: String {
        switch self {
        case .model: "3D Model"
        case .emoji: "Emoji"
        case .image: "Own Image"
        case .dot: "Dot"
        case .none: "Nothing"
        }
    }
}

extension VideoSettings.Sky: Titled {
    var title: String {
        switch self {
        case .day: "Day"
        case .sunset: "Sunset"
        case .night: "Night"
        }
    }
}

extension VideoSettings.Borders: Titled {
    var title: String {
        switch self {
        case .none: "Off"
        case .countries: "Countries"
        case .states: "Countries and States"
        }
    }
}

extension VideoSettings.LineColoring: Titled {
    var title: String {
        switch self {
        case .solid: "One Colour"
        case .elevation: "By Elevation"
        case .speed: "By Speed"
        }
    }
}

extension VideoSettings.Names: Titled {
    var title: String {
        switch self {
        case .never: "Off"
        case .onArrival: "On Arrival"
        case .stay: "Stay"
        }
    }
}

extension VideoSettings.NamePlace: Titled {
    var title: String {
        switch self {
        case .atPin: "At the Point"
        case .banner: "Large, Below"
        }
    }
}

extension VideoSettings.NameDetail: Titled {
    var title: String {
        switch self {
        case .none: "Nothing"
        case .date: "Date"
        case .elevation: "Elevation"
        case .distance: "Distance So Far"
        }
    }
}

extension VideoSettings.Font: Titled {
    var title: String {
        switch self {
        case .modern: "Modern"
        case .rounded: "Rounded"
        case .wide: "Wide"
        case .poster: "Poster"
        case .elegant: "Elegant"
        case .typewriter: "Typewriter"
        }
    }
}

extension VideoSettings.TextLook: Titled {
    var title: String {
        switch self {
        case .clear: "Clear"
        case .light: "Light Card"
        case .dark: "Dark Card"
        }
    }
}

extension VideoSettings.InfoPlace: Titled {
    var title: String {
        switch self {
        case .top: "Top"
        case .bottom: "Bottom"
        }
    }
}

extension TripTotal {
    var title: String {
        switch self {
        case .distance: "Distance"
        case .overland: "Overland Distance"
        case .days: "Days"
        case .countries: "Countries"
        case .continents: "Continents"
        case .stops: "Stops"
        case .flights: "Flights"
        case .aroundEarth: "Times Around the Earth"
        case .climb: "Metres Climbed"
        }
    }
}

/// Pictures of the models for buttons, drawn once for each colour and never on the main thread: there are thousands of
/// little triangles in the people.
enum ModelPictures {
    private final class Box: @unchecked Sendable {
        let lock = NSLock()
        var made: [String: UIImage] = [:]
    }

    private static let box = Box()

    private static func key(_ kind: ModelKind, _ color: RGB) -> String { "\(kind.rawValue) \(color.hex)" }

    static func ready(_ kind: ModelKind, _ color: RGB) -> UIImage? {
        box.lock.lock()
        defer { box.lock.unlock() }
        return box.made[key(kind, color)]
    }

    static func make(_ kind: ModelKind, _ color: RGB) async -> UIImage {
        if let i = ready(kind, color) { return i }
        return await Task.detached(priority: .userInitiated) {
            let image = draw(kind, color)
            keep(image, key(kind, color))
            return image
        }.value
    }

    private static func keep(_ image: UIImage, _ key: String) {
        box.lock.lock()
        defer { box.lock.unlock() }
        if box.made.count > 150 { box.made = [:] }
        box.made[key] = image
    }

    private static func draw(_ kind: ModelKind, _ color: RGB) -> UIImage {
        let side = 56.0, icon = ModelIcon(kind, color: color)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 3
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { c in
            let g = c.cgContext
            g.setLineWidth(0.3)
            for s in icon.shapes {
                let ink = UIColor(red: s.color.x, green: s.color.y, blue: s.color.z, alpha: 1).cgColor
                g.setFillColor(ink)
                g.setStrokeColor(ink)
                g.beginPath()
                for (i, p) in s.corners.enumerated() {
                    let q = CGPoint(x: 1 + p.x * (side - 2), y: 1 + p.y * (side - 2))
                    if i == 0 { g.move(to: q) } else { g.addLine(to: q) }
                }
                g.closePath()
                g.drawPath(using: .fillStroke)
            }
        }
    }
}

struct ModelPicture: View {
    let kind: ModelKind
    let color: RGB
    @State private var image: UIImage?

    init(kind: ModelKind, color: RGB) {
        self.kind = kind
        self.color = color
        _image = State(initialValue: ModelPictures.ready(kind, color))
    }

    var body: some View {
        ZStack {
            if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fit) } else { Color.clear }
        }
        .task(id: color) {
            // The colour picker runs through many colours while it's dragged.
            if image != nil, ModelPictures.ready(kind, color) == nil { try? await Task.sleep(for: .seconds(0.25)) }
            guard !Task.isCancelled else { return }
            let new = await ModelPictures.make(kind, color)
            if !Task.isCancelled { image = new }
        }
    }
}
