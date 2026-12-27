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
        for _ in 0..<4 { tap("Continue") }
        tap("Not now")
        tap("Finish setup")
        XCTAssertTrue(app.buttons["Start practice"].waitForExistence(timeout: 5))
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
        XCTAssertTrue(app.staticTexts["Overview"].waitForExistence(timeout: 10))
        tap("Done")

        app.tabBars.buttons["Sessions"].tap()
        let row = text(containing: "3 swings")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        row.tap()
        XCTAssertTrue(app.staticTexts["Overview"].waitForExistence(timeout: 5))
        tap("Edit swing 1")
        tap("Not a swing")
        tap("Remove swing")
        XCTAssertTrue(app.buttons["Edit swing 3"].waitForNonExistence(timeout: 5), "The remaining swings are renumbered")
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(text(containing: "2 swings").waitForExistence(timeout: 5))
    }

    func testChooseAndClearAGoal() {
        launch("-skipOnboarding", "-simulated", "-openGoal")
        let choice = text(containing: "Hit my tempo")
        XCTAssertTrue(choice.waitForExistence(timeout: 30))
        choice.tap()
        XCTAssertTrue(app.staticTexts["Level 1 of 5"].waitForExistence(timeout: 5))
        app.navigationBars.buttons.firstMatch.tap()
        XCTAssertTrue(text(containing: "Hit my tempo, Level 1 of 5").waitForExistence(timeout: 5), "Practice shows the goal")
        text(containing: "Hit my tempo, Level 1 of 5").tap()
        tap("Clear goal")
        XCTAssertTrue(app.staticTexts["Clear this goal?"].waitForExistence(timeout: 5))
        app.buttons.matching(NSPredicate(format: "label == 'Clear goal'")).allElementsBoundByIndex.last { $0.isHittable }?.tap()
        XCTAssertTrue(app.staticTexts["What do you want to work on?"].waitForExistence(timeout: 5))
    }

    func testDrillStartsPracticeAndMissedSwingIsNoted() {
        launch("-skipOnboarding", "-simulated", "-openDrills")
        let drill = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Count it out'")).firstMatch
        XCTAssertTrue(drill.waitForExistence(timeout: 30))
        drill.tap()
        tap("Start practice with this drill")
        XCTAssertTrue(app.buttons["Remove drill"].waitForExistence(timeout: 10))
        tap("Missed a swing")
        XCTAssertTrue(text(containing: "1 missed swing noted").waitForExistence(timeout: 5))
    }

    func testMetronomeFollowsTheClub() {
        launch("-skipOnboarding", "-simulated", "-startTab", "practice")
        XCTAssertTrue(app.buttons["Iron"].waitForExistence(timeout: 30))
        app.buttons["Iron"].tap()
        XCTAssertTrue(text(containing: "for full swings").waitForExistence(timeout: 5))
        app.buttons["Putting"].tap()
        XCTAssertTrue(text(containing: "2.0 : 1 in").waitForExistence(timeout: 5))
        app.buttons["Iron"].tap()
        XCTAssertTrue(text(containing: "3.0 : 1 in").waitForExistence(timeout: 5))
    }

    func testLabelASwing() {
        launch("-skipOnboarding", "-simulated", "-seedFixtures", "-openLatestSwing")
        XCTAssertTrue(app.buttons["Add a label"].waitForExistence(timeout: 30))
        app.buttons["Add a label"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("8 iron")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.buttons["Label: 8 iron"].waitForExistence(timeout: 5))
    }

    func testProgressOpensTrendAndTarget() {
        launch("-skipOnboarding", "-simulated", "-seedFixtures", "-sampleCoach", "-startTab", "progress")
        let row = app.buttons.matching(NSPredicate(format: "label == 'Tempo'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        XCTAssertTrue((row.value as? String ?? "").contains("usual range"))
        row.tap()
        XCTAssertTrue(app.staticTexts["Session averages"].waitForExistence(timeout: 5))
        for _ in 0..<4 where !app.sliders["Ratio"].isHittable { app.swipeUp() }
        XCTAssertTrue(app.sliders["Ratio"].isHittable, "The tempo target can be set here")
    }

    func testOneSwingIsShownInEveryChapter() {
        launch("-skipOnboarding", "-simulated", "-seedFixtures", "-openLatestSession")
        XCTAssertTrue(app.staticTexts["Tempo by swing"].waitForExistence(timeout: 30))
        tap("Replay")
        sleep(2)
        tap("Next: Swing 1")
        XCTAssertTrue(app.buttons["Showing Swing 1"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Showing Average"].exists, "Every chapter follows the choice")
        tap("Replay")
        XCTAssertTrue(text(containing: "hips seen from above, turned 44 degrees").exists, "The drawing shows swing 1")
        tap("Previous: Average")
        XCTAssertTrue(app.buttons["Showing Average"].waitForExistence(timeout: 5))
    }

    func testProOverlayIsRememberedAndNeverInvents() {
        launch("-skipOnboarding", "-simulated", "-seedFixtures", "-openLatestSession", "-hipImpact", "20")
        XCTAssertTrue(app.staticTexts["Tempo by swing"].waitForExistence(timeout: 30))
        let hips = app.switches["Hips: compare with typical pro range"], path = app.switches["Hand path: compare with typical pro range"]
        for _ in 0..<10 where !(hips.exists && hips.isHittable) { app.swipeUp() }
        XCTAssertEqual(hips.value as? String, "Off")
        XCTAssertFalse(text(containing: "typical pro range at impact").exists)
        hips.tap()
        XCTAssertTrue(text(containing: "typical pro range at impact, 32 to 50 degrees open").waitForExistence(timeout: 5))
        XCTAssertTrue(text(containing: "12° less turn than the typical pro range").exists)
        XCTAssertTrue(text(containing: "No pro data").exists, "The top and finish have no sourced number")
        XCTAssertEqual(path.value as? String, "Off", "Each graphic has its own switch")
        app.terminate()
        app.launchArguments = ["-openLatestSession"] // no reset
        app.launch()
        XCTAssertTrue(app.staticTexts["Tempo by swing"].waitForExistence(timeout: 30))
        for _ in 0..<10 where !(hips.exists && hips.isHittable) { app.swipeUp() }
        XCTAssertEqual(hips.value as? String, "On", "The choice survives a relaunch")
        hips.tap()
        XCTAssertTrue(text(containing: "typical pro range at impact").waitForNonExistence(timeout: 5))
    }

    func testMarkedShotsCalibrateTheFace() {
        launch("-skipOnboarding", "-simulated", "-seedFixtures", "-openLatestSession", "-face", "closed")
        XCTAssertTrue(text(containing: "Likely closed").waitForExistence(timeout: 30))
        XCTAssertFalse(text(containing: "Low confidence").exists)
        XCTAssertTrue(text(containing: "Illustration, not a measured club face").exists)
        tap("Mark where shots started")
        XCTAssertTrue(text(containing: "Calibrated from 11 marked shots").waitForExistence(timeout: 5))
        tap("Swing 1 started left")
        XCTAssertTrue(text(containing: "Calibrated from 12 marked shots").waitForExistence(timeout: 5))
        tap("Swing 1 started left")
        XCTAssertTrue(text(containing: "Calibrated from 11 marked shots").waitForExistence(timeout: 5), "Tapping again clears the mark")
    }

    func testFaceIsLowConfidenceBeforeCalibration() {
        launch("-skipOnboarding", "-simulated", "-seedFixtures", "-openLatestSession", "-leftHanded")
        XCTAssertTrue(text(containing: "Not sure").waitForExistence(timeout: 30))
        XCTAssertTrue(text(containing: "Low confidence").exists)
        XCTAssertTrue(text(containing: "0 of 10 shots marked").exists)
    }

    func testCameraReviewShowsSway() {
        launch("-skipOnboarding", "-simulated", "-openCamera", "-cameraReview")
        XCTAssertTrue(text(containing: "sway, Top").waitForExistence(timeout: 30))
        XCTAssertTrue(text(containing: "sway, Impact").exists)
        XCTAssertTrue((text(containing: "sway, Top").value as? String ?? "").contains("in."), "Sway is given in inches")
        XCTAssertTrue(text(containing: "hips seen from above").exists)
        tap("Replay")
        tap("Next: Swing 1")
        XCTAssertTrue(app.buttons["Showing Swing 1"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Showing Average"].exists)
        for _ in 0..<8 where !app.staticTexts["Body angles"].exists { app.swipeUp() }
        XCTAssertTrue(app.staticTexts["Body angles"].exists)
    }

    func testHeightIsKept() {
        launch("-skipOnboarding", "-simulated", "-startTab", "profile")
        XCTAssertTrue(app.staticTexts["Height"].waitForExistence(timeout: 30))
        // A menu picker is a button named after its row, its value, or both.
        let row = app.cells.containing(.staticText, identifier: "Height").firstMatch
        let picker = row.buttons.firstMatch
        if picker.exists { picker.tap() } else { row.tap() }
        let choice = app.buttons.matching(NSPredicate(format: "label LIKE '5*10*'")).firstMatch
        for _ in 0..<6 where !choice.waitForExistence(timeout: 1) { app.swipeUp() }
        XCTAssertTrue(choice.exists, "The menu offers 5 ft 10 in")
        let label = choice.label
        choice.tap()
        XCTAssertTrue(text(containing: label).waitForExistence(timeout: 5))
        sleep(2) // saving happens in the background
        app.terminate()
        app.launchArguments = ["-startTab", "profile"] // no reset
        app.launch()
        XCTAssertTrue(app.staticTexts["Height"].waitForExistence(timeout: 30))
        XCTAssertTrue(text(containing: label).waitForExistence(timeout: 5), "The height survives a relaunch")
    }

    func testRenameASession() {
        launch("-skipOnboarding", "-simulated", "-seedFixtures", "-openLatestSession")
        XCTAssertTrue(app.buttons["Rename session"].waitForExistence(timeout: 30))
        app.buttons["Rename session"].tap()
        let field = app.alerts.textFields.firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        field.typeText("Onboarding!")
        app.alerts.buttons["Save"].tap()
        XCTAssertTrue(app.navigationBars["Onboarding!"].waitForExistence(timeout: 5))
    }

    func testSessionTableListsEverySwing() {
        launch("-skipOnboarding", "-simulated", "-seedFixtures", "-openLatestSession")
        tap("All measurements", timeout: 30)
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Swing 1, Iron'")).firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        XCTAssertTrue((row.value as? String ?? "").contains("Backswing time"))
    }

    func testBackupReportsItsResult() {
        launch("-skipOnboarding", "-simulated", "-seedFixtures", "-startTab", "profile", "-openBackup")
        XCTAssertTrue(app.buttons["Choose a backup file"].waitForExistence(timeout: 30))
        tap("Create a backup")
        XCTAssertTrue(app.buttons["Save or share it"].waitForExistence(timeout: 30))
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
        launch("-skipOnboarding", "-simulated", "-startTab", "profile")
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
        XCTAssertTrue(app.buttons["End"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["End"].isHittable, "Ending needs no scrolling in landscape")
        tap("End")
        XCTAssertTrue(app.buttons["End and see summary"].waitForExistence(timeout: 5))
    }
}
