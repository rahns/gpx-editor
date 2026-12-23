import XCTest

/// Drives the real app with real touches, and keeps a screenshot of each step.
final class EditorUITests: XCTestCase {
    private var app: XCUIApplication!

    override func setUp() {
        continueAfterFailure = false
        app = XCUIApplication()
        let stops = [("Lisbon", 38.7223, -9.1393), ("Madrid", 40.4168, -3.7038), ("Barcelona", 41.3874, 2.1686),
                     ("Lyon", 45.7640, 4.8357), ("Zurich", 47.3769, 8.5417)]
        var gpx = "<gpx version=\"1.1\" creator=\"test\">"
        for (tag, open, close) in [("wpt", "", ""), ("trkpt", "<trk><trkseg>", "</trkseg></trk>")] {
            gpx += open
            for (i, s) in stops.enumerated() {
                gpx += "<\(tag) lat=\"\(s.1)\" lon=\"\(s.2)\"><time>2025-03-0\(i + 1)T10:00:00+00:00</time>"
                if tag == "wpt" { gpx += "<name>\(s.0)</name>" }
                gpx += "</\(tag)>"
            }
            gpx += close
        }
        app.launchEnvironment["GPX_SAMPLE"] = gpx + "</gpx>"
        app.launch()
        XCTAssertTrue(app.buttons["Points"].waitForExistence(timeout: 30))
    }

    private func shot(_ name: String) {
        sleep(2)
        let a = XCTAttachment(screenshot: app.screenshot())
        a.name = name
        a.lifetime = .keepAlways
        add(a)
    }

    private var pointCount: String { app.buttons["file"].label }

    private func pick(_ name: String) {
        app.buttons["Points"].tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", name)).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        row.tap()
        XCTAssertTrue(app.staticTexts["coordinate"].waitForExistence(timeout: 10))
        sleep(2)
    }

    private var handle: XCUIElement { app.descendants(matching: .any)["handle"].firstMatch }

    func testDragUndoRedo() {
        shot("1 whole file")
        pick("Madrid")
        shot("2 point selected")
        let before = app.staticTexts["coordinate"].label
        XCTAssertEqual(before, "40.4168, -3.7038")
        XCTAssertTrue(handle.waitForExistence(timeout: 5))
        let start = handle.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        start.press(forDuration: 0.1, thenDragTo: start.withOffset(CGVector(dx: 60, dy: -90)))
        shot("3 point dragged")
        let after = app.staticTexts["coordinate"].label
        XCTAssertNotEqual(before, after)
        app.buttons["Undo"].tap()
        XCTAssertEqual(app.staticTexts["coordinate"].label, before)
        app.buttons["Redo"].tap()
        XCTAssertEqual(app.staticTexts["coordinate"].label, after)
    }

    func testAddAfterAndRename() {
        pick("Lyon")
        app.buttons["Add"].tap()
        app.buttons["Add After This Point"].tap()
        XCTAssertTrue(app.buttons["Done"].waitForExistence(timeout: 5))
        app.windows.firstMatch.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.35)).tap()
        sleep(1)
        shot("4 adding points")
        app.buttons["Done"].tap()
        XCTAssertTrue(pointCount.contains("6 points"), pointCount)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'estimated'")).firstMatch.exists)
        app.buttons["Edit"].tap()
        let name = app.textFields["name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Geneva")
        shot("5 edit form")
        app.buttons["Save"].tap()
        XCTAssertTrue(app.staticTexts["Geneva"].waitForExistence(timeout: 5))
    }

    func testTapLineSelectAreaAndDelete() {
        app.buttons["Select Area"].tap()
        let area = app.descendants(matching: .any)["area"].firstMatch
        XCTAssertTrue(area.waitForExistence(timeout: 5))
        area.coordinate(withNormalizedOffset: CGVector(dx: 0.02, dy: 0.2))
            .press(forDuration: 0.1, thenDragTo: area.coordinate(withNormalizedOffset: CGVector(dx: 0.98, dy: 0.8)))
        XCTAssertTrue(app.staticTexts["5 points selected"].waitForExistence(timeout: 5))
        shot("6 area selected")
        app.buttons["Delete"].tap()
        XCTAssertTrue(pointCount.contains("0 points"), pointCount)
        app.buttons["Undo"].tap()
        XCTAssertTrue(pointCount.contains("5 points"), pointCount)
    }

    func testListAndExport() {
        app.buttons["Points"].tap()
        XCTAssertTrue(app.navigationBars["Points"].waitForExistence(timeout: 5))
        shot("7 list")
        app.buttons["Done"].tap()
        app.buttons["Export"].tap()
        let sheet = app.otherElements["ActivityListView"]
        XCTAssertTrue(sheet.waitForExistence(timeout: 20))
        shot("8 export")
    }

    func testEditsSurviveClosingTheApp() {
        pick("Madrid")
        app.buttons["Delete"].tap()
        XCTAssertTrue(pointCount.contains("4 points"), pointCount)
        sleep(3)
        app.terminate()
        app.launchEnvironment = [:]
        app.launch()
        XCTAssertTrue(app.buttons["Points"].waitForExistence(timeout: 30))
        XCTAssertTrue(pointCount.contains("4 points"), pointCount)
        XCTAssertTrue(pointCount.contains("Sample.gpx"), pointCount)
    }

    func testHundredThousandPoints() {
        app.terminate()
        app.launchEnvironment = ["GPX_POINTS": "100000"]
        app.launch()
        XCTAssertTrue(app.buttons["Points"].waitForExistence(timeout: 60))
        XCTAssertTrue(pointCount.contains("100000 points") || pointCount.contains("100,000 points"), pointCount)
        shot("9 big file")
        app.buttons["Points"].tap()
        XCTAssertTrue(app.navigationBars["Points"].waitForExistence(timeout: 20))
        app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Point 3'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["coordinate"].waitForExistence(timeout: 20))
        shot("10 big file point")
        app.buttons["Delete"].tap()
        XCTAssertTrue(pointCount.contains("99999") || pointCount.contains("99,999"), pointCount)
    }
}
