import Foundation
import SwingCore
import SwingSession
import UIKit

/// DEBUG launch arguments for driving screens from `simctl launch`.
/// `-startTab <practice|progress|sessions|profile>`, `-skipOnboarding`, `-simulated`, `-autoStart`, `-stopAfter <s>`,
/// `-resetData`, `-seedFixtures`, `-openLatestSwing`, `-openLatestSession`, `-openCompare`, `-openDevices`,
/// `-openCamera`, `-openGoal`, `-openDrills`, `-openDrill`, `-openMeasurement`, `-table`, `-openAudio`, `-openBackup`, `-openDiagnostics`, `-export`, `-atTop`, `-openCalibration`,
/// `-onboardingStep <number>`, `-scrollY <points>`,
/// `-cameraReview` (with `-openCamera`: a made-up filmed swing, because the simulator has no camera),
/// `-atAddress` (the other hip view), `-leftHanded`, `-pro` (every Pro overlay on), `-hipImpact <degrees>`, `-face <open|square|closed|unsure|disagree>` (marked fixture
/// shots and a latest session with that face), `-markShots` (opens the marking sheet),
/// `-goal <kind>`, `-seedPutts` and `-seedTwoClubs` (change the latest fixture session), `-sampleCoach`.
enum LaunchOptions {
    #if DEBUG
    private static let arguments = ProcessInfo.processInfo.arguments
    static func has(_ flag: String) -> Bool { arguments.contains(flag) }
    static func number(after flag: String) -> Double? { text(after: flag).flatMap(Double.init) }
    static func text(after flag: String) -> String? {
        guard let i = arguments.firstIndex(of: flag), arguments.indices.contains(i + 1) else { return nil }
        return arguments[i + 1]
    }
    static var onboardingStep: Int? { number(after: "-onboardingStep").map { Int($0) } }
    static var startTab: AppTab? { text(after: "-startTab").flatMap(AppTab.init) }
    #else
    static func has(_ flag: String) -> Bool { false }
    static var onboardingStep: Int? { nil }
    static var startTab: AppTab? { nil }
    #endif

    @MainActor static func apply(to controller: PracticeController) async {
        #if DEBUG
        if has("-resetData") {
            await controller.deleteAllData()
            MetronomeSettings.forgetPaces()
            ProGraphic.forgetAll()
        }
        if has("-leftHanded") { controller.settings.handedness = .left; controller.settings.watchWrist = .right }
        if has("-pro") { for graphic in ProGraphic.allCases { UserDefaults.standard.set(true, forKey: graphic.key) } }
        if has("-skipOnboarding"), onboardingStep == nil { controller.settings.hasCompletedOnboarding = true }
        if has("-simulated") { controller.setSimulated(true) }
        if has("-seedFixtures") { await Fixtures.seed(controller.store) }
        if let kind = text(after: "-goal").flatMap(PracticeGoal.Kind.init) { await controller.setGoal(kind) }
        if has("-autoStart") {
            // Sources publish their first status asynchronously.
            try? await Task.sleep(for: .milliseconds(500))
            await controller.start(club: .iron)
            if let seconds = number(after: "-stopAfter") {
                Task { try? await Task.sleep(for: .seconds(seconds)); await controller.stop() }
            }
        }
        if let y = number(after: "-scrollY") {
            Task {
                try? await Task.sleep(for: .seconds(3))
                @MainActor func find(_ view: UIView) -> UIScrollView? {
                    if let scroll = view as? UIScrollView, scroll.contentSize.height > scroll.bounds.height { return scroll }
                    for child in view.subviews.reversed() { if let found = find(child) { return found } }
                    return nil
                }
                let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }
                windows.first.flatMap(find)?.setContentOffset(CGPoint(x: 0, y: y), animated: false)
            }
        }
        #endif
    }
}
