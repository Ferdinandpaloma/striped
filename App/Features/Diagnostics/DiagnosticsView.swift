import SwiftUI
import SwingCore
import SwingSession
import UIKit

/// Live figures for finding out why a sensor or the swing detection misbehaves. Refreshes once a second while visible.
struct DiagnosticsView: View {
    @Environment(PracticeController.self) private var controller
    @Environment(\.scenePhase) private var scenePhase
    @State private var report: DiagnosticsReport?
    @State private var errors: [String] = []
    @State private var hasCopied = false

    var body: some View {
        SettingsForm {
            if let report {
                if report.isSimulated { Section { SimulatedBanner(text: "Simulated sensors. None of these figures come from hardware.").listRowInsets(EdgeInsets()).listRowBackground(Color.clear) } }
                Section {
                    NavigationLink("Tune swing detection") { DetectionTuningView() }
                    Button(hasCopied ? "Copied" : "Copy report", systemImage: hasCopied ? "checkmark" : "doc.on.doc") {
                        UIPasteboard.general.string = report.text(settings: controller.settings, errors: errors)
                        hasCopied = true
                    }
                    ShareLink("Share report", item: report.text(settings: controller.settings, errors: errors))
                } footer: { ListFooter("The report has sensor figures and detection events. It leaves out device names, notes and swing labels.") }
                Section(heading: "Recording") { ForEach(report.recording) { DiagnosticRow(item: $0) } }
                ForEach(report.sensors) { sensor in
                    Section {
                        LabeledContent {
                            StatusChip(text: sensor.state.displayName, symbol: sensor.state.symbol, tone: sensor.state.tone)
                        } label: { Label(sensor.name ?? sensor.source.displayName, systemImage: sensor.source.symbol) }
                        ForEach(sensor.rows) { DiagnosticRow(item: $0) }
                        if !sensor.details.isEmpty {
                            DisclosureGroup("Source details") { ForEach(sensor.details) { DiagnosticRow(item: $0) } }
                        }
                    } header: { ListHeading(sensor.source.displayName) }
                }
                Section {
                    if errors.isEmpty { Text("None since the app was opened").foregroundStyle(Palette.inkSecondary) }
                    ForEach(Array(errors.enumerated()), id: \.offset) { Text($0.element).font(.footnote).foregroundStyle(Palette.ink).textSelection(.enabled) }
                } header: { ListHeading("Recent errors") }
                Section {
                    if report.events.isEmpty {
                        Text("Events show here while you record. Each swing-like movement is listed with the check that rejected it.")
                            .foregroundStyle(Palette.inkSecondary)
                    }
                    ForEach(report.events) { EventRow(line: $0) }
                } header: { ListHeading("Detection events") }
            } else { ProgressView() }
        }
        .navigationTitle("Diagnostics")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            var ticks = 0
            while !Task.isCancelled {
                let details = await controller.deviceDetails()
                guard !Task.isCancelled else { return }
                report = DiagnosticsReport(controller, details: details)
                // Reading the log is slower than everything else here.
                if ticks % 10 == 0 { errors = await currentErrors() }
                ticks += 1
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .task(id: hasCopied) {
            guard hasCopied else { return }
            try? await Task.sleep(for: .seconds(2))
            hasCopied = false
        }
    }

    private func currentErrors() async -> [String] {
        let logged = await DiagnosticsReport.loggedErrors()
        return [controller.errorMessage].compactMap { $0 } + logged
    }
}

/// Side by side, or stacked when the text does not fit.
private struct DiagnosticRow: View {
    let item: DiagnosticItem
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack { label; Spacer(minLength: 12); value }
            VStack(alignment: .leading, spacing: 2) { label; value }
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
    private var label: some View { Text(item.label).foregroundStyle(Palette.inkSecondary) }
    private var value: some View { Text(item.value).monospacedDigit().foregroundStyle(Palette.ink) }
}

struct EventRow: View {
    let line: EventLine
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: symbol).foregroundStyle(tint).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(line.title).foregroundStyle(Palette.ink)
                if !line.detail.isEmpty { Text(line.detail).font(.footnote).foregroundStyle(Palette.inkSecondary) }
            }
            Spacer(minLength: 0)
            Text(line.time).font(.footnote).monospacedDigit().foregroundStyle(Palette.inkSecondary)
        }
        .font(.subheadline)
        .accessibilityElement(children: .combine)
    }
    private var symbol: String {
        switch line.kind {
        case .detected: "checkmark.circle"
        case .rejected: "xmark.circle"
        case .flaggedMissed: "flag"
        case .flaggedFalse: "trash"
        }
    }
    private var tint: Color {
        switch line.kind {
        case .detected: Palette.good
        case .rejected: Palette.inkSecondary
        case .flaggedMissed, .flaggedFalse: Palette.caution
        }
    }
}

#if DEBUG
#Preview { PreviewHost { NavigationStack { DiagnosticsView() } } }
#endif
