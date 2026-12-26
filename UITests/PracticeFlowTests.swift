import XCTest

/// Drives the real app with simulated sensors.
@MainActor
final class PracticeFlowTests: XCTestCase {
    private let app = XCUIApplication()

    override func setUp() async throws { continueAfterFailure = false }

    override func tearDown() async throws { XCUIDevice.shared.orientation = .portrait }

    private func launch(_ arguments: String...) {
        app.launchArguments = ["-resetData"] + arguments
        app.launch()
    }

    private func tap(_ label: String, timeout: TimeInterval = 8, file: StaticString = #filePath, line: UInt = #line) {
        let button = app.buttons[label].firstMatch
        _ = button.waitForExistence(timeout: 3)
        // List rows below the fold are only created as they scroll into view.
        for _ in 0..<8 where !(button.exists && button.isHittable) { app.swipeUp() }
        XCTAssertTrue(button.waitForExistence(timeout: timeout), "No button “\(label)”", file: file, line: line)
        button.tap()
    }

    private func text(containing part: String) -> XCUIElement {
        app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", part)).firstMatch
    }

    func testOnboardingReachesHome() {
        launch()
        tap("Set up my sensors")
        for _ in 0..<3 { tap("Continue") }
        tap("Not now")
        tap("Finish setup")
        XCTAssertTrue(app.staticTexts["Ready to practice?"].waitForExistence(timeout: 5))
        XCTAssertFalse(text(containing: "Simulated").exists, "Real mode must not claim to be simulated")
    }

    func testRecordReviewAndRemove() {
        launch()
        tap("Try with simulated sensors")
        tap("Start practice")
        XCTAssertTrue(text(containing: "2 swings").waitForExistence(timeout: 30))
        tap("Pause")
        XCTAssertTrue(app.buttons["Resume"].waitForExistence(timeout: 5))
        tap("Resume")
        XCTAssertTrue(text(containing: "3 swings").waitForExistence(timeout: 25))
        tap("End")
        tap("End and see summary")
        XCTAssertTrue(app.navigationBars["Session"].waitForExistence(timeout: 10))
        tap("Done")

        app.tabBars.buttons["History"].tap()
        let row = text(containing: "3 swings")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.navigationBars["Session"].waitForExistence(timeout: 5))
        tap("Edit swing 1")
        tap("Not a swing")
        tap("Remove swing")
        XCTAssertTrue(app.buttons["Edit swing 3"].waitForNonExistence(timeout: 5), "The remaining swings are renumbered")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(text(containing: "2 swings").waitForExistence(timeout: 5))
    }

    func testChipsAndPuttsAskForAWristSensor() {
        launch("-skipOnboarding", "-startTab", "practice") // real sensors, and no watch in the simulator
        XCTAssertTrue(app.buttons["Iron"].waitForExistence(timeout: 30))
        let notice = text(containing: "needs an Apple Watch or arm sensor")
        XCTAssertFalse(notice.exists)
        for club in ["Chipping", "Putting"] {
            app.buttons[club].tap() // scrolls the row to the button
            XCTAssertTrue(text(containing: "\(club) needs an Apple Watch").waitForExistence(timeout: 5))
        }
    }

    func testEraseReturnsToFirstLaunch() {
        launch("-skipOnboarding", "-simulated", "-startTab", "settings")
        tap("Delete all data")
        XCTAssertTrue(app.staticTexts["Delete everything?"].waitForExistence(timeout: 5))
        // The confirmation repeats the row's label.
        let matches = app.buttons.matching(NSPredicate(format: "label == 'Delete all data'"))
        let confirmation = matches.allElementsBoundByIndex.last { $0.isHittable }
        confirmation?.tap()
        let erased = app.buttons["Set up my sensors"].waitForExistence(timeout: 8)
        if !erased {
            let shot = XCTAttachment(screenshot: app.screenshot())
            shot.lifetime = .keepAlways
            add(shot)
        }
        XCTAssertTrue(erased, "Erasing returns to first launch. Matches: \(matches.count)")
    }

    func testSimulatedCalibration() {
        launch("-skipOnboarding", "-simulated", "-openDevices")
        let watch = text(containing: "Simulated Apple Watch")
        XCTAssertTrue(watch.waitForExistence(timeout: 8))
        watch.tap()
        let calibrate = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Calibrate'")).firstMatch
        XCTAssertTrue(calibrate.waitForExistence(timeout: 5))
        calibrate.tap()
        let start = app.buttons.matching(NSPredicate(format: "label ENDSWITH 'countdown'")).firstMatch
        XCTAssertTrue(start.waitForExistence(timeout: 5))
        start.tap()
        XCTAssertTrue(app.staticTexts["Calibrated"].waitForExistence(timeout: 30))
        tap("Done")
    }

    func testLandscapePracticeStaysUsable() {
        launch("-skipOnboarding", "-simulated", "-startTab", "practice")
        XCUIDevice.shared.orientation = .landscapeLeft
        tap("Start practice")
        tap("End")
        XCTAssertTrue(app.buttons["End and see summary"].waitForExistence(timeout: 5))
    }
}
