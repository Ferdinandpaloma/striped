import Foundation
import SwingCore
import SwingSession
import UIKit

/// DEBUG launch arguments for driving screens from `simctl launch`.
/// `-startTab <home|practice|history|settings>`, `-skipOnboarding`, `-simulated`, `-autoStart`,
/// `-seedFixtures`, `-openLatestSwing`, `-openLatestSession`, `-openCompare`, `-openDevices`,
/// `-progress`, `-scrollY <points>`.
enum LaunchOptions {
    #if DEBUG
    private static let arguments = ProcessInfo.processInfo.arguments
    static func has(_ flag: String) -> Bool { arguments.contains(flag) }
    static var startTab: AppTab? {
        guard let i = arguments.firstIndex(of: "-startTab"), arguments.indices.contains(i + 1) else { return nil }
        return AppTab(rawValue: arguments[i + 1])
    }
    #else
    static func has(_ flag: String) -> Bool { false }
    static var startTab: AppTab? { nil }
    #endif

    @MainActor static func apply(to controller: PracticeController) async {
        #if DEBUG
        if has("-skipOnboarding") { controller.settings.hasCompletedOnboarding = true }
        if has("-simulated") { controller.setSimulated(true) }
        if has("-seedFixtures") { await Fixtures.seed(controller.store) }
        if has("-autoStart") {
            // Sources publish their first status asynchronously.
            try? await Task.sleep(for: .milliseconds(500))
            await controller.start(club: .iron)
        }
        if let i = arguments.firstIndex(of: "-scrollY"), arguments.indices.contains(i + 1), let y = Double(arguments[i + 1]) {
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
