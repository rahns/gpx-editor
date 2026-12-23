import XCTest
#if canImport(FoundationXML)
import FoundationXML
#endif
@testable import GPXCore

/// Opens, edits and saves every GPX file in a folder, checking the reader against a general XML parser:
/// `GPX_SAMPLES=/path/to/files swift test --package-path Core --filter SampleFileTests`
/// The files stay out of the repo, as real tracks are private.
final class SampleFileTests: XCTestCase {
    /// What a general XML parser finds in the file.
    private final class Reference: NSObject, XMLParserDelegate {
        var points: [(lat: String, lon: String)] = []
        var times = 0, elevations = 0
        private var stack: [String] = []
        private var text = ""

        func parser(_ p: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                    attributes a: [String: String] = [:]) {
            let local = name.split(separator: ":").last.map(String.init) ?? name
            if ["wpt", "trkpt", "rtept"].contains(local) { points.append((a["lat"] ?? "", a["lon"] ?? "")) }
            stack.append(local)
            text = ""
        }
        func parser(_ p: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ p: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let local = stack.removeLast()
            let inPoint = stack.last.map { ["wpt", "trkpt", "rtept"].contains($0) } ?? false
            if inPoint, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                if local == "time" { times += 1 } else if local == "ele" { elevations += 1 }
            }
            text = ""
        }
    }

    private func reference(_ data: Data) -> Reference? {
        let r = Reference(), p = XMLParser(data: data)
        p.delegate = r
        return p.parse() ? r : nil
    }

    func testEverySampleFile() throws {
        guard let folder = ProcessInfo.processInfo.environment["GPX_SAMPLES"] else { throw XCTSkip("GPX_SAMPLES isn't set") }
        let files = (FileManager.default.enumerator(atPath: folder)?.allObjects as? [String] ?? [])
            .filter { $0.lowercased().hasSuffix(".gpx") }.sorted()
        XCTAssertFalse(files.isEmpty)
        var opened = 0
        for name in files {
            let data = try Data(contentsOf: URL(fileURLWithPath: folder).appendingPathComponent(name))
            let valid = reference(data)
            do {
                let document = try GPXDocument(data: data)
                opened += 1
                if valid == nil { print("SAMPLE \(name): opened, though it isn't valid XML") }
                try check(document, data, valid, name)
            } catch let e as GPXError {
                print("SAMPLE \(name): refused, \(e) (valid XML: \(valid != nil), points: \(valid?.points.count ?? 0))")
            }
        }
        print("SAMPLE opened \(opened) of \(files.count)")
    }

    private func check(_ document: GPXDocument, _ data: Data, _ valid: Reference?, _ name: String) throws {
        XCTAssertEqual(Data(try document.serialized()), data, "\(name): unedited copy differs")
        let points = document.lists.flatMap(\.points)
        if let valid {
            XCTAssertEqual(points.count, valid.points.count, "\(name): points")
            let matching = zip(points, valid.points).allSatisfy {
                $0.lat == Double($1.lat.trimmingCharacters(in: .whitespaces)) && $0.lon == Double($1.lon.trimmingCharacters(in: .whitespaces))
            }
            XCTAssertTrue(matching, "\(name): coordinates")
            XCTAssertEqual(points.count { !$0.time.isNaN }, valid.times, "\(name): times")
            XCTAssertEqual(points.count { !$0.elevation.isNaN }, valid.elevations, "\(name): elevations")
        }

        for l in document.lists.indices {
            var e = GPXEditor(document)
            let ref = PointRef(list: l, index: document.lists[l].points.count / 2)
            e.move(ref, lat: 12.3456789, lon: -98.7654321)
            e.update(ref, PointValues(lat: 1.5, lon: 2.5, elevation: 321, time: 1.7e9, name: "Edited & <checked>"))
            _ = e.insert(list: l, at: ref.index, lat: 3.5, lon: 4.5)
            _ = e.insert(list: l, at: e.document.lists[l].points.count, lat: 5.5, lon: 6.5)
            e.delete([l: [0]])
            let saved = Data(try e.document.serialized())
            if valid != nil { XCTAssertNotNil(reference(saved), "\(name), list \(l): edited file isn't valid XML") }
            let again = try GPXDocument(data: saved)
            let before = e.document.lists.filter { !$0.points.isEmpty }
            XCTAssertEqual(again.lists.map(\.points.count), before.map(\.points.count), "\(name), list \(l): points after saving")
            let same = zip(again.lists.flatMap(\.points), before.flatMap(\.points)).allSatisfy {
                $0.lat == $1.lat && $0.lon == $1.lon
                    && ($0.elevation.isNaN ? $1.elevation.isNaN : abs($0.elevation - $1.elevation) < 0.001)
                    && ($0.time.isNaN ? $1.time.isNaN : abs($0.time - $1.time) < 0.002)
            }
            XCTAssertTrue(same, "\(name), list \(l): values after saving")
            while e.undoLabel != nil { e.undo() }
            XCTAssertEqual(Data(try e.document.serialized()), data, "\(name), list \(l): undo")
        }
    }
}
