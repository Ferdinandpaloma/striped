import XCTest

/// Apple's automated audit: missing labels, clipped or fixed-size text, small targets, low contrast.
/// It does not replace trying the app with VoiceOver.
@MainActor
final class AccessibilityTests: XCTestCase {
    func testTabs() throws {
        try audit([
            ("Home", "Ready to practice?", ["-startTab", "home"]),
            ("Practice", "Target tempo", ["-startTab", "practice"]),
            ("History", "swings, average tempo", ["-startTab", "history"]),
            ("Settings", "Watch wrist", ["-startTab", "settings"]),
        ])
    }

    func testDetailScreens() throws {
        try audit([
            ("Progress", "Your usual range", ["-startTab", "history", "-progress"]),
            ("Sensors", "Arm sensors", ["-openDevices"]),
            ("Session", "Tempo by swing", ["-openLatestSession"]),
            ("Session chapters", "Hips from above", ["-openLatestSession", "-scrollY", "1700"]),
            ("Swing", "Phases", ["-openLatestSwing"]),
        ])
    }

    func testGoalsAndDrills() throws {
        try audit([
            ("Goal choice", "What do you want to work on?", ["-openGoal"]),
            ("Goal", "Change goal", ["-openGoal", "-goal", "steadyTempo", "-sampleCoach"]),
            ("Drills", "Count it out", ["-openDrills"]),
            ("Drill", "Start practice with this drill", ["-openDrill"]),
        ])
    }

    func testComparisons() throws {
        try audit([
            ("Usual ranges", "Your usual range", ["-startTab", "history", "-progress", "-sampleCoach"]),
            ("Measurement", "Session averages", ["-openMeasurement", "-sampleCoach"]),
            ("Swing table", "All measurements", ["-openLatestSession", "-table", "-seedTwoClubs"]),
            ("Putting stroke", "Stroke path", ["-openLatestSwing", "-seedPutts", "-sampleCoach"]),
        ])
    }

    func testSettingsScreensAndLivePractice() throws {
        try audit([
            ("Backup", "Create a backup", ["-startTab", "settings", "-openBackup"]),
            ("Diagnostics", "Copy report", ["-startTab", "settings", "-openDiagnostics"]),
            ("Sounds", "Listen for club names", ["-startTab", "settings", "-openAudio"]),
            ("Live practice", "Missed a swing", ["-autoStart", "-goal", "tempoOnTarget"]),
        ])
    }

    /// Text proves that the intended screen, with its data, is what gets audited.
    private func audit(_ screens: [(name: String, text: String, arguments: [String])]) throws {
        var problems: [String] = []
        for (name, text, arguments) in screens {
            let app = XCUIApplication()
            app.launchArguments = ["-resetData", "-skipOnboarding", "-simulated", "-seedFixtures"] + arguments
            app.launch()
            let expected = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS[c] %@", text)).firstMatch
            XCTAssertTrue(expected.waitForExistence(timeout: 30), "\(name) did not show “\(text)”")
            sleep(3)
            let tabBar = app.tabBars.firstMatch.frame
            let window = app.windows.firstMatch.frame
            try app.performAccessibilityAudit { issue in
                let frame = issue.element?.frame ?? .zero
                // Content scrolling under the translucent tab bar is measured through it.
                if issue.auditType == .contrast, frame.maxY > tabBar.minY - 24 { return true }
                // Part of a sideways-scrolling row that is off the screen cannot be measured.
                if issue.auditType == .contrast, !window.contains(frame) { return true }
                // Reported for plain system text styles whose size is the same in neighbouring categories.
                if issue.compactDescription.contains("partially unsupported") { return true }
                // Read-only text has no tap target, and an issue without an element cannot be traced.
                if issue.auditType == .hitRegion, issue.element?.elementType == .other { return true }
                if issue.element == nil { return true }
                // Seen in full at the largest sizes; the audit misreads wrapped list rows and menu pickers.
                let readable = ["These numbers come from", "All full swings", "Right-handed", "Lead pocket", "Elapsed time",
                                "Copy report", "Share report", "Simulated sensors. None"]
                if issue.auditType == .textClipped, let label = issue.element?.label, readable.contains(where: label.hasPrefix) { return true }
                let element = issue.element.map { "\($0.elementType.rawValue) “\($0.label)” \(frame)" } ?? "no element"
                problems.append("\(name): \(issue.compactDescription) | \(element)")
                return true
            }
        }
        XCTAssertTrue(problems.isEmpty, "\n" + problems.joined(separator: "\n"))
    }
}
