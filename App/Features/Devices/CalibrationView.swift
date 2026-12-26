import AudioToolbox
import SwiftUI
import SwingCore
import SwingSession
import UIKit

/// Countdown, hold still, result. Sounds and haptics carry the flow because the phone may be in a pocket.
struct CalibrationView: View {
    enum Stage: Equatable { case intro, countdown(Int), holding, done(SensorCalibration), failed(String) }

    let source: SensorSource
    @Environment(PracticeController.self) private var controller
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var stage = Stage.intro
    @State private var run: Task<Void, Never>?

    /// Time to pocket the phone and settle.
    private var countdown: Int { source == .phone ? 10 : 5 }

    var body: some View {
        NavigationStack {
            Page {
                switch stage {
                case .intro: intro
                case .countdown(let n): large("\(n)", source == .phone ? "Put your iPhone in place and take your address position" : "Take your address position")
                case .holding: large("Hold still", "Keep your address position until you hear the tone")
                case .done(let calibration): done(calibration)
                case .failed(let message): failed(message)
                }
            }
            .navigationTitle("Calibrate \(source.displayName)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Recording cannot be interrupted once it starts; it takes under three seconds.
                    if stage != .holding { Button("Close") { dismiss() } }
                }
            }
        }
        .interactiveDismissDisabled(stage == .holding)
        .onDisappear { run?.cancel() }
        .handlesErrorsInline()
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 20) {
            Card(spacing: 16) {
                HowToStep(number: 1, art: wearing, text: place)
                HowToStep(number: 2, art: .address, text: "Take your address position with a club and settle. You’ll hear ticks while you do.")
                HowToStep(number: 3, art: .tone, text: "When the ticks stop, hold still until a tone tells you it’s done.")
            }
            Button("Start \(countdown)-second countdown", action: start).buttonStyle(PrimaryButtonStyle())
        }
    }

    private var wearing: SetupArt.Subject {
        switch source {
        case .phone: .phone(controller.settings.phonePlacement, controller.settings.handedness)
        case .watch: .watch(controller.settings.watchWrist, controller.settings.watchCrown)
        case .headphones: .headphones
        case .externalLeadArm, .externalTrailArm: .armSensor
        }
    }

    private var place: String {
        switch source {
        case .phone: "After you tap start, put your iPhone in your \(controller.settings.phonePlacement == .waistband ? "waistband or belt clip" : controller.settings.phonePlacement.displayName.lowercased())."
        case .watch: "Wear your watch the way you do when you play."
        case .headphones: "Put your headphones in and look where the ball would be."
        default: "Strap the sensor on so it can’t slip."
        }
    }

    private func large(_ title: String, _ message: String) -> some View {
        VStack(spacing: 14) {
            Text(title).font(.system(size: 88, weight: .semibold, design: .serif)).monospacedDigit()
                .minimumScaleFactor(0.4).lineLimit(1).foregroundStyle(Palette.ink)
                .contentTransition(.numericText(countsDown: true))
            Text(message).font(.title3).multilineTextAlignment(.center).foregroundStyle(Palette.inkSecondary)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 80)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }

    private func done(_ calibration: SensorCalibration) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionHeading("Calibrated", detail: calibration.quality >= 0.45
                ? "Swingwright will measure your angles from this position."
                : "You moved a little, so this baseline is rough. Another try could improve it.")
            Card { ConfidenceBadge(confidence: calibration.quality) }
            if controller.settings.useSimulatedSensors { SimulatedBanner(text: "This was a simulated calibration, so it was not saved.") }
            Button("Done") { dismiss() }.buttonStyle(PrimaryButtonStyle())
            Button("Calibrate again", action: start).buttonStyle(SecondaryButtonStyle())
        }
    }

    private func failed(_ message: String) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            SectionHeading("That didn’t work", detail: message)
            Button("Try again", action: start).buttonStyle(PrimaryButtonStyle())
        }
    }

    private func start() {
        run?.cancel()
        run = Task {
            for n in stride(from: countdown, to: 0, by: -1) {
                withAnimation(reduceMotion ? nil : .default) { stage = .countdown(n) }
                AudioServicesPlaySystemSound(1103)
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return }
            }
            stage = .holding
            UIAccessibility.post(notification: .announcement, argument: "Hold still")
            let result = await controller.calibrate(source)
            AudioServicesPlayAlertSound(result == nil ? 1053 : 1057)
            UINotificationFeedbackGenerator().notificationOccurred(result == nil ? .error : .success)
            if let result { stage = .done(result) } else {
                // Shown inline instead of as an alert.
                stage = .failed(controller.errorMessage ?? "No motion arrived from this sensor. Check that it is connected, then try again.")
                controller.errorMessage = nil
            }
        }
    }
}
