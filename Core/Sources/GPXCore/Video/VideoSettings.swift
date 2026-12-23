import Foundation

/// A colour as the settings store it: 0xRRGGBB.
struct RGB: Codable, Equatable, Hashable, Sendable {
    var hex: UInt32

    init(_ hex: UInt32) { self.hex = hex & 0xFFFFFF }
    init(red: Double, green: Double, blue: Double) {
        func byte(_ v: Double) -> UInt32 { UInt32((min(max(v, 0), 1) * 255).rounded()) }
        hex = byte(red) << 16 | byte(green) << 8 | byte(blue)
    }

    var red: Double { Double(hex >> 16 & 255) / 255 }
    var green: Double { Double(hex >> 8 & 255) / 255 }
    var blue: Double { Double(hex & 255) / 255 }
    var vector: SIMD3<Double> { SIMD3(red, green, blue) }
    var luminance: Double { 0.299 * red + 0.587 * green + 0.114 * blue }

    func mixed(with o: RGB, _ f: Double) -> RGB {
        RGB(red: red + (o.red - red) * f, green: green + (o.green - green) * f, blue: blue + (o.blue - blue) * f)
    }

    init(from decoder: Decoder) throws { hex = try decoder.singleValueContainer().decode(UInt32.self) & 0xFFFFFF }
    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode(hex)
    }

    static let white = RGB(0xFFFFFF), black = RGB(0x000000), orange = RGB(0xF2541B)
}

/// Everything about a video that can be chosen.
struct VideoSettings: Codable, Equatable, Sendable {
    enum Aspect: String, Codable, CaseIterable, Sendable {
        case reel = "9:16", portrait = "4:5", classicPortrait = "3:4", square = "1:1", classic = "4:3", wide = "16:9", cinema = "21:9"
        var ratio: Double {
            switch self {
            case .reel: 9.0 / 16
            case .portrait: 4.0 / 5
            case .classicPortrait: 3.0 / 4
            case .square: 1
            case .classic: 4.0 / 3
            case .wide: 16.0 / 9
            case .cinema: 21.0 / 9
            }
        }
    }
    enum MapStyle: String, Codable, CaseIterable, Sendable { case satellite, hybrid, standard, muted }
    enum Timing: String, Codable, CaseIterable, Sendable {
        /// Longer legs take longer, but less than in proportion, so short ones aren't over in a blink.
        case balanced
        case steady, recorded, equalLegs
    }
    enum CameraMode: String, Codable, CaseIterable, Sendable { case follow, orbit, overview }
    enum Marker: String, Codable, CaseIterable, Sendable { case model, emoji, image, dot, none }
    enum Sky: String, Codable, CaseIterable, Sendable { case day, sunset, night }
    enum Borders: String, Codable, CaseIterable, Sendable { case none, countries, states }
    enum LineColoring: String, Codable, CaseIterable, Sendable { case solid, elevation, speed }
    enum Pins: String, Codable, CaseIterable, Sendable { case none, named, every, distance }
    enum PinStyle: String, Codable, CaseIterable, Sendable { case pin, dot, flag, number }
    enum Names: String, Codable, CaseIterable, Sendable { case never, onArrival, stay }
    enum NamePlace: String, Codable, CaseIterable, Sendable { case atPin, banner }
    enum NameDetail: String, Codable, CaseIterable, Sendable { case none, date, elevation, distance }
    enum Font: String, Codable, CaseIterable, Sendable { case modern, rounded, wide, poster, elegant, typewriter }
    /// `clear` writes straight on the map, over a soft shade; the others put text on a card.
    enum TextLook: String, Codable, CaseIterable, Sendable { case clear, light, dark }
    enum InfoPlace: String, Codable, CaseIterable, Sendable { case top, bottom }

    // Format
    var aspect = Aspect.reel
    /// Pixels along the shorter side.
    var resolution = 1080
    var fps = 30
    var hevc = true
    /// Draws videos with the map as the preview has it, instead of fetching every last detail first.
    var previewMap = true

    // Map
    var mapStyle = MapStyle.satellite
    var dark = false
    var terrain = false
    var terrainScale = 1.5
    /// Wide views show the Earth as a ball; close up it's flat either way.
    var globe = true
    var sky = Sky.day
    var stars = true
    var borders = Borders.none
    var borderColor = RGB.white
    var countryNames = false
    var cityNames = false
    var placeNameSize = 1.0
    /// Names in the phone's language rather than in English.
    var localNames = true

    // Speed. Seconds, all of them.
    var timing = Timing.balanced
    var travel = 24.0
    var stopHold = 0.6
    var intro = 2.5
    var outro = 4.0
    /// Travel across gaps between tracks; off jumps over them.
    var joinGaps = true

    // Camera
    var camera = CameraMode.follow
    var tilt = 50.0
    var zoom = 1.0
    var autoZoom = true
    var rotation = 0.0
    var smoothness = 0.5
    /// Off turns the map so that the traveller always heads up the screen.
    var northUp = false

    // Traveller
    var marker = Marker.model
    /// Guesses a model for each stretch. Not part of a look, so choosing one doesn't turn it back on.
    var automaticModel = true
    var model = ModelKind.car
    var emoji = "🚗"
    /// Emoji and images turn with the route.
    var markerTurns = false
    /// An image of one's own lies on the map like a sticker, instead of standing up.
    var imageLies = false
    /// Width over height, and a number that changes with every new image.
    var imageAspect = 1.0
    var imageVersion = 0
    var markerSize = 1.0
    var markerColor = RGB(0xE8432E)

    /// Never picks a plane by itself.
    var overland = false

    // Line
    var lineColoring = LineColoring.solid
    var lineColor = RGB(0xFFC21A)
    var lineWidth = 1.0
    var lineOutline = true
    var showAhead = true
    var flightArcs = true

    // Pins and names
    var pins = Pins.named
    var pinStyle = PinStyle.pin
    var pinColor = RGB.orange
    var pinSize = 1.0
    var pinsStay = true
    var pinDrop = true
    /// For `.distance`: one every so many kilometres (or miles).
    var pinDistance = 10.0
    var names = Names.onArrival
    var namePlace = NamePlace.atPin
    var nameDetail = NameDetail.none
    var numberUnnamed = false
    var nameSize = 1.0

    // The story of the trip
    /// Countries light up as they're entered.
    var fillCountries = false
    var fillColor = RGB(0xFFB21A)
    /// Shows a flag and a name at every border.
    var countryCards = false
    var showDay = false
    var showCountries = false
    /// The big numbers, in the order they're shown.
    var totals: [TripTotal] = [.distance, .days, .countries, .stops]
    /// Shows them at the start too, to catch people who scroll by.
    var openingTotals = false
    var endTurn = true

    // Text on screen
    var font = Font.wide
    var textLook = TextLook.clear
    var showTitle = true
    var title = ""
    var subtitle = ""
    var showDistance = true
    var showDate = false
    var showElevation = false
    var showSpeed = false
    var showProfile = false
    var showProgress = false
    var showSummary = true
    var infoPlace = InfoPlace.bottom
    var infoSize = 1.0
    var miles = false
    /// Keeps text away from where Instagram, TikTok and YouTube put their buttons.
    var clearOfButtons = true

    /// The short side of the preview, and of a video that's made as quickly.
    static let previewSide = 540

    /// As the video is really made: the fast kind has the preview's size, and fewer frames.
    var asMade: VideoSettings {
        guard previewMap else { return self }
        var s = self
        s.resolution = Self.previewSide
        s.fps = 24
        return s
    }

    /// Even numbers, as video encoders need.
    var pixelSize: (width: Int, height: Int) { size(shortSide: resolution) }

    func size(shortSide: Int) -> (width: Int, height: Int) {
        func even(_ v: Double) -> Int { Int((v / 2).rounded()) * 2 }
        let s = Double(shortSide), r = aspect.ratio
        return r < 1 ? (even(s), even(s / r)) : (even(s * r), even(s))
    }

    /// A round number that gives somewhere around ten markers.
    static func markerDistance(for metres: Double, miles: Bool) -> Double {
        let whole = metres / (miles ? 1609.344 : 1000)
        return [0.5, 1, 2, 5, 10, 20, 50, 100, 200, 500].first { whole / $0 <= 14 } ?? 1000
    }

    /// Fits the speed to a newly opened file: long trips get longer videos, but not a minute of standing still.
    mutating func suit(_ route: Route) {
        let legs = Double(route.legs.filter { !$0.isGap }.count), stops = Double(max(route.stops.count, 1))
        travel = (min(max(14 + legs * 1.2, 16), 60)).rounded()
        stopHold = (min(0.8, 20 / stops) * 20).rounded() / 20
        pinDistance = Self.markerDistance(for: route.metres, miles: miles)
        title = route.title
        subtitle = ""
    }

    // MARK: Storing

    /// Settings saved by another version of the app: unknown keys are ignored and missing or bad ones keep their default.
    static func decode(_ data: Data) -> VideoSettings {
        let fallback = VideoSettings()
        guard let saved = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let base = try? JSONEncoder().encode(fallback),
              var merged = (try? JSONSerialization.jsonObject(with: base)) as? [String: Any] else { return fallback }
        for (key, value) in saved where merged[key] != nil {
            let before = merged[key]
            merged[key] = value
            if (try? JSONDecoder().decode(VideoSettings.self, from: JSONSerialization.data(withJSONObject: merged))) == nil {
                merged[key] = before
            }
        }
        return (try? JSONDecoder().decode(VideoSettings.self, from: JSONSerialization.data(withJSONObject: merged))) ?? fallback
    }
}

/// Ready-made looks. Each changes only what makes the look; the format, title and units stay as they are.
enum VideoPreset: String, CaseIterable, Sendable {
    case overland, trip, trail, race, night, atlas, simple

    var title: String {
        switch self {
        case .overland: "Overland Epic"
        case .trip: "Big Trip"
        case .trail: "Mountain Trail"
        case .race: "Race Day"
        case .night: "Night Map"
        case .atlas: "Paper Atlas"
        case .simple: "Clean Line"
        }
    }

    var symbol: String {
        switch self {
        case .overland: "globe.europe.africa.fill"
        case .trip: "airplane"
        case .trail: "mountain.2.fill"
        case .race: "stopwatch"
        case .night: "moon.stars.fill"
        case .atlas: "map"
        case .simple: "scribble.variable"
        }
    }

    /// Names of what someone changed by hand since `last`, the settings as a look left them, that this look would change again.
    func replaces(_ now: VideoSettings, since last: VideoSettings?) -> [String] {
        var then = now
        apply(to: &then)
        // From before the app kept track: it was probably the look that's closest.
        let last = last ?? Self.allCases.map { p in var s = now; p.apply(to: &s); return s }.min { Self.changes(now, $0).count < Self.changes(now, $1).count }!
        let mine = Set(Self.changes(now, last)), lost = Set(Self.changes(now, then)).intersection(mine)
        var names: [String] = []
        for (key, name) in Self.names where lost.contains(key) && !names.contains(name) { names.append(name) }
        return names
    }

    private static func changes(_ a: VideoSettings, _ b: VideoSettings) -> [String] {
        func fields(_ s: VideoSettings) -> [String: NSObject] {
            ((try? JSONSerialization.jsonObject(with: JSONEncoder().encode(s))) as? [String: Any] ?? [:]).compactMapValues { $0 as? NSObject }
        }
        let x = fields(a), y = fields(b)
        return names.map(\.key).filter { x[$0] != y[$0] }
    }

    /// Everything a look can change, as the options call it.
    static let names: [(key: String, name: String)] = [
        ("mapStyle", "Map"), ("dark", "Dark Map"), ("terrain", "3D Landscape"), ("terrainScale", "Height of Hills"), ("sky", "Sky"), ("stars", "Stars"),
        ("borders", "Borders"), ("borderColor", "Border Colour"), ("countryNames", "Country Names"), ("cityNames", "Major City Names"),
        ("northUp", "Turn with the Route"), ("camera", "Camera"), ("tilt", "Tilt"), ("zoom", "Zoom"), ("autoZoom", "Closer on Short Stretches"),
        ("rotation", "Rotation"), ("smoothness", "Smoothness"), ("timing", "Speed"), ("stopHold", "Pause at Stops"), ("intro", "Opening"), ("outro", "Ending"),
        ("marker", "Traveller"), ("markerSize", "Traveller Size"), ("markerColor", "Traveller Colour"), ("overland", "Never Show a Plane"),
        ("lineColoring", "Line Colour"), ("lineColor", "Line Colour"), ("lineWidth", "Line Thickness"), ("lineOutline", "Line Outline"),
        ("showAhead", "Show the Route Ahead"), ("flightArcs", "Flights in an Arc"), ("pins", "Points"), ("pinStyle", "Points"), ("pinColor", "Point Colour"),
        ("pinsStay", "Stay After Passing"), ("pinDrop", "Drop into Place"), ("names", "Names"), ("namePlace", "Names"), ("nameDetail", "Below the Name"),
        ("fillCountries", "Light Up Countries"), ("fillColor", "Country Colour"), ("countryCards", "Flag at Every Border"), ("showCountries", "Count Countries"),
        ("showDay", "Count Days"), ("totals", "The Big Numbers"), ("openingTotals", "The Big Numbers"), ("showSummary", "The Big Numbers"), ("endTurn", "Turn the Earth at the End"),
        ("font", "Font"), ("textLook", "Text Style"), ("showTitle", "Title"), ("showDistance", "Distance"), ("showDate", "Date"), ("showSpeed", "Speed on Screen"),
        ("showElevation", "Elevation"), ("showProfile", "Elevation Profile"), ("showProgress", "Progress Bar"),
    ]

    func apply(to s: inout VideoSettings) {
        let d = VideoSettings()
        s.mapStyle = d.mapStyle; s.dark = d.dark; s.terrain = d.terrain; s.terrainScale = d.terrainScale
        s.sky = d.sky; s.stars = d.stars; s.borders = d.borders; s.borderColor = d.borderColor; s.countryNames = d.countryNames; s.cityNames = d.cityNames; s.northUp = d.northUp
        s.timing = d.timing; s.stopHold = d.stopHold
        s.camera = d.camera; s.tilt = d.tilt; s.zoom = d.zoom; s.autoZoom = d.autoZoom; s.rotation = d.rotation; s.smoothness = d.smoothness
        s.marker = d.marker; s.markerSize = d.markerSize; s.markerColor = d.markerColor
        s.lineColoring = d.lineColoring; s.lineColor = d.lineColor; s.lineWidth = d.lineWidth; s.lineOutline = d.lineOutline
        s.showAhead = d.showAhead; s.flightArcs = d.flightArcs
        s.pins = d.pins; s.pinStyle = d.pinStyle; s.pinColor = d.pinColor; s.pinsStay = d.pinsStay; s.pinDrop = d.pinDrop
        s.names = d.names; s.namePlace = d.namePlace; s.nameDetail = d.nameDetail
        s.font = d.font; s.textLook = d.textLook
        s.showDistance = d.showDistance; s.showDate = d.showDate; s.showElevation = d.showElevation
        s.showSpeed = d.showSpeed; s.showProfile = d.showProfile; s.showProgress = d.showProgress
        s.overland = d.overland; s.fillCountries = d.fillCountries; s.fillColor = d.fillColor; s.countryCards = d.countryCards
        s.showDay = d.showDay; s.showCountries = d.showCountries; s.totals = d.totals; s.openingTotals = d.openingTotals; s.endTurn = d.endTurn
        s.showTitle = d.showTitle; s.showSummary = d.showSummary
        switch self {
        case .overland:
            s.overland = true; s.sky = .night; s.borders = .countries; s.fillCountries = true; s.countryCards = true
            s.showDay = true; s.showCountries = true; s.openingTotals = true; s.intro = max(s.intro, 4); s.outro = max(s.outro, 5)
            s.totals = [.distance, .days, .countries, .continents, .flights, .aroundEarth]
        case .trip:
            s.showDate = true; s.stopHold = 0.8; s.nameDetail = .date; s.borders = .countries
        case .trail:
            s.terrain = true; s.tilt = 62; s.lineColoring = .elevation; s.showElevation = true; s.showProfile = true
            s.timing = .steady; s.smoothness = 0.8
        case .race:
            s.camera = .follow; s.tilt = 58; s.timing = .recorded; s.lineColoring = .speed; s.showSpeed = true
            s.pins = .distance; s.names = .onArrival; s.showProgress = true; s.stopHold = 0; s.font = .poster
        case .night:
            s.mapStyle = .muted; s.dark = true; s.sky = .night; s.lineColor = RGB(0x35E0FF); s.pinColor = RGB(0xFF4F9A)
            s.markerColor = RGB(0xFF4F9A); s.lineOutline = false
        case .atlas:
            s.mapStyle = .standard; s.northUp = true; s.tilt = 0; s.lineColor = RGB(0xD9362B); s.pinStyle = .dot
            s.pinColor = RGB(0xD9362B); s.names = .stay; s.font = .elegant; s.textLook = .light
        case .simple:
            s.mapStyle = .muted; s.camera = .overview; s.tilt = 0; s.marker = .dot; s.pins = .none; s.names = .never
            s.lineColor = RGB(0x1F6BFF); s.markerColor = RGB(0x1F6BFF); s.showAhead = false; s.font = .modern; s.textLook = .light
        }
    }
}
