import Foundation

/// One track point, route point or waypoint. Kept small and flat: files can hold hundreds of thousands.
struct GPXPoint: Equatable, Sendable {
    struct Flags: OptionSet, Sendable {
        let rawValue: UInt8
        static let coordinateChanged = Flags(rawValue: 1)
        static let elevationChanged = Flags(rawValue: 2)
        static let timeChanged = Flags(rawValue: 4)
        static let nameChanged = Flags(rawValue: 8)
        /// The time was worked out from the neighbours, not recorded.
        static let timeEstimated = Flags(rawValue: 16)
        /// A waypoint that repeats a track point (Polarsteps writes every stop twice). Edited through its track point.
        static let linkedCopy = Flags(rawValue: 32)
        static let anyChange: Flags = [.coordinateChanged, .elevationChanged, .timeChanged, .nameChanged]
    }

    var id: UInt32
    var lat: Double
    var lon: Double
    /// Metres, NaN when the file has none.
    var elevation: Double = .nan
    /// Seconds since 1970, NaN when the file has none.
    var time: Double = .nan
    var flags: Flags = []
    /// Where the element sits in the original file. `start` is -1 for a point added in the app.
    /// `gap` is where the whitespace in front of it begins.
    var gap: Int32 = -1
    var start: Int32 = -1
    var end: Int32 = -1

    var isNew: Bool { start < 0 }

    static func == (a: GPXPoint, b: GPXPoint) -> Bool {
        a.id == b.id && a.lat == b.lat && a.lon == b.lon && a.flags == b.flags
            && a.elevation.bitPattern == b.elevation.bitPattern && a.time.bitPattern == b.time.bitPattern
    }
}

struct PointList: Sendable {
    enum Kind: Sendable { case waypoints, track, route }
    let kind: Kind
    /// Element name as written in the file, with its prefix if it has one.
    let tag: String
    let title: String
    var points: [GPXPoint]

    /// Waypoints stand alone; tracks and routes are joined by a line.
    var isLine: Bool { kind != .waypoints }
}

enum GPXError: LocalizedError, Equatable {
    case empty, notGPX, truncated, tooLarge, encoding, noPoints
    case badCoordinate(Int)

    var errorDescription: String? {
        switch self {
        case .empty: "The file is empty."
        case .notGPX: "This isn't a GPX file."
        case .truncated: "The file is cut off or its XML is broken, so it can't be edited safely."
        case .tooLarge: "Files over 2 GB aren't supported."
        case .encoding: "Only UTF-8 GPX files are supported."
        case .noPoints: "The file has no points in it."
        case .badCoordinate(let n): "Point \(n) has a missing or impossible latitude or longitude."
        }
    }
}

/// A GPX file as its original bytes plus lists of points that refer back into them.
/// Saving copies the original bytes for everything that wasn't edited, so nothing the app
/// doesn't understand (extensions, metadata, formatting) is lost.
struct GPXDocument: Sendable {
    enum Piece: Sendable {
        case raw(Range<Int>)
        case list(Int)
    }

    let source: [UInt8]
    let pieces: [Piece]
    var lists: [PointList]
    var names: [UInt32: String]
    /// Track point ↔ the waypoint that repeats it, both ways.
    var links: [UInt32: UInt32]
    var nextID: UInt32

    /// A track without any points, to start from scratch.
    static func blank() throws -> GPXDocument {
        try GPXDocument(bytes: Array("""
        <?xml version="1.0" encoding="UTF-8"?>
        <gpx version="1.1" creator="GPX to Reel" xmlns="http://www.topografix.com/GPX/1/1">
          <trk>
            <name>New Trip</name>
            <trkseg>
            </trkseg>
          </trk>
        </gpx>

        """.utf8), allowingEmpty: true)
    }

    var pointCount: Int {
        lists.reduce(0) { $0 + $1.points.count { !$0.flags.contains(.linkedCopy) } }
    }

    func name(of point: GPXPoint) -> String? {
        // The waypoint's name comes first: that's the one a person gave, as with the steps of a Polarsteps trip.
        links[point.id].flatMap { names[$0] } ?? names[point.id]
    }
}
