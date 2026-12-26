import SwiftUI
import SwingCore
import SwingSensors
import SwingSession
import UIKit

/// The three built-in sensors, plus external ones when the app knows about any.
struct DeviceList: View {
    /// Off where there is no navigation stack to push onto.
    var showsDetails = true
    @Environment(PracticeController.self) private var controller
    var body: some View {
        VStack(spacing: 0) {
            ForEach(Array([SensorSource.watch, .headphones, .phone].enumerated()), id: \.element) { index, source in
                if index > 0 { Divider().overlay(Palette.line).padding(.leading, 54) }
                if showsDetails {
                    NavigationLink(value: DeviceLink(source: source)) { DeviceRow(source: source, status: controller.devices[source]) }
                        .buttonStyle(.plain)
                        .accessibilityHint("Shows details and calibration")
                } else {
                    DeviceRow(source: source, status: controller.devices[source])
                }
            }
        }
        .background(Palette.card, in: .rect(cornerRadius: 24))
    }
}

/// One glance before practice: what is ready, and what to do about the rest.
struct ReadinessCard: View {
    @Environment(PracticeController.self) private var controller
    private static let sources: [SensorSource] = [.watch, .headphones, .phone]

    var body: some View {
        let missing = Self.sources.filter { controller.devices[$0]?.state.isUsable != true }
        NavigationLink(value: DevicesLink()) {
            Card(spacing: 14) {
                HStack(spacing: 8) {
                    ForEach(Self.sources) { source in
                        let isReady = !missing.contains(source)
                        VStack(spacing: 6) {
                            Image(systemName: source.symbol).font(.title2).foregroundStyle(isReady ? Palette.ink : Palette.neutralMark).frame(height: 30)
                            Label(isReady ? "Ready" : "Not ready", systemImage: isReady ? "checkmark" : "circle.dashed")
                                .labelStyle(TightLabelStyle()).font(.caption.weight(.medium))
                                .foregroundStyle(isReady ? Palette.good : Palette.inkSecondary)
                        }
                        .frame(maxWidth: .infinity)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("\(source.displayName), \(controller.devices[source]?.state.displayName ?? "Not found")")
                    }
                }
                if !missing.isEmpty {
                    Divider().overlay(Palette.line)
                    ForEach(missing) { source in
                        VStack(alignment: .leading, spacing: 1) {
                            Text(source.displayName).font(.subheadline.weight(.semibold)).foregroundStyle(Palette.ink)
                            Text(source.nextStep(controller.devices[source]) ?? "").font(.subheadline).foregroundStyle(Palette.inkSecondary)
                        }
                    }
                }
            }
            .multilineTextAlignment(.leading)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Shows sensors and calibration")
    }
}

struct DeviceRow: View {
    let source: SensorSource
    let status: DeviceStatus?
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(spacing: 12))
        layout {
            Image(systemName: source.symbol).font(.title3).foregroundStyle(Palette.ink).frame(width: 28).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(status?.name ?? source.displayName).font(.headline).foregroundStyle(Palette.ink)
                if let step = source.nextStep(status) { Text(step).font(.subheadline).foregroundStyle(Palette.inkSecondary) }
                if let line = telemetry { Text(line).font(.caption).monospacedDigit().foregroundStyle(Palette.inkSecondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            DeviceStateChip(state: status?.state)
        }
        .padding(14)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    private var telemetry: String? {
        guard let status else { return nil }
        var parts: [String] = []
        if status.isSimulated, status.name?.localizedCaseInsensitiveContains("simulated") != true { parts.append("Simulated") }
        if let rate = status.sampleRate { parts.append(String(format: "%.0f Hz", rate)) }
        if let battery = status.batteryLevel { parts.append("Battery " + Format.percent(battery * 100)) }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }
}

struct DeviceStateChip: View {
    let state: ConnectionState?
    var body: some View {
        if let state {
            StatusChip(text: state.displayName, symbol: state.symbol, tone: state.tone)
        } else {
            StatusChip(text: "Not found", symbol: "circle.dashed")
        }
    }
}

struct DevicesView: View {
    @Environment(PracticeController.self) private var controller
    @State private var isPreparing = false

    private var externals: [DeviceStatus] {
        [SensorSource.externalLeadArm, .externalTrailArm]
            .filter { BluetoothIMUManager.shared.remembered[$0] != nil }.compactMap { controller.devices[$0] }
    }

    var body: some View {
        Page {
            if controller.settings.useSimulatedSensors { SimulatedBanner(text: "Simulated sensors are on, so your real devices are not being read.") }
            VStack(spacing: 12) {
                DeviceList()
                Button {
                    isPreparing = true
                    Task { await controller.prepareDevices(); isPreparing = false }
                } label: {
                    if isPreparing { ProgressView() } else { Text("Check sensors and permissions") }
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(isPreparing || controller.isActive)
            }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Arm sensors", detail: "Optional Bluetooth motion sensors.")
                if !externals.isEmpty {
                    VStack(spacing: 0) {
                        ForEach(externals) { status in
                            NavigationLink(value: DeviceLink(source: status.source)) { DeviceRow(source: status.source, status: status) }
                                .buttonStyle(.plain)
                                .accessibilityHint("Shows details and calibration")
                        }
                    }
                    .background(Palette.card, in: .rect(cornerRadius: 24))
                }
                if controller.settings.useSimulatedSensors {
                    Text("Turn off simulated sensors to use a paired arm sensor.").font(.subheadline).foregroundStyle(Palette.inkSecondary)
                }
                NavigationLink(externals.isEmpty ? "Pair an arm sensor" : "Manage paired sensors") { BluetoothPairingView() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .navigationTitle("Sensors")
    }
}

struct DeviceDetailView: View {
    let source: SensorSource
    @Environment(PracticeController.self) private var controller
    @State private var isCalibrating = LaunchOptions.has("-openCalibration")

    var body: some View {
        let status = controller.devices[source]
        Page {
            Card {
                DeviceStateChip(state: status?.state)
                Text(source.purpose).foregroundStyle(Palette.ink)
                if case .failed(let message) = status?.state { Text(message).foregroundStyle(Palette.bad) }
                if let detail = status?.detail { Text(detail).font(.subheadline).foregroundStyle(Palette.inkSecondary) }
                if status?.state == .permissionDenied, let url = URL(string: UIApplication.openSettingsURLString) {
                    Link("Open iOS Settings", destination: url).font(.headline).frame(minHeight: 44)
                }
                if status?.state == .needsPermission {
                    Button("Allow access") { Task { await controller.prepareDevices() } }.font(.headline).frame(minHeight: 44)
                }
            }
            TileGrid {
                StatTile(label: "Sample rate", value: status?.sampleRate.map { String(format: "%.0f Hz", $0) },
                         note: status?.sampleRate == nil ? "Shown while recording" : nil)
                StatTile(label: "Battery", value: status?.batteryLevel.map { Format.percent($0 * 100) },
                         note: status?.batteryLevel == nil ? "Not reported by this device" : nil)
            }
            calibration(status)
            Card {
                Text("If it isn’t working").font(.cardHeading)
                ForEach(troubleshooting, id: \.self) { tip in
                    Label(tip, systemImage: "wrench.adjustable").font(.subheadline)
                        .foregroundStyle(Palette.ink)
                }
            }
        }
        .navigationTitle(status?.name ?? source.displayName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $isCalibrating) { CalibrationView(source: source) }
    }

    @ViewBuilder private func calibration(_ status: DeviceStatus?) -> some View {
        Card {
            Text("Calibration").font(.cardHeading)
            if let calibration = controller.calibrations[source] {
                Text("Last calibrated \(calibration.date.formatted(.relative(presentation: .named))).")
                ConfidenceBadge(confidence: calibration.quality)
            } else {
                Text("Not calibrated yet. Readings still work, but angles are less certain.").foregroundStyle(Palette.inkSecondary)
            }
            Button(controller.calibrations[source] == nil ? "Calibrate" : "Calibrate again") { isCalibrating = true }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(status?.state.isUsable != true || controller.isActive)
            if status?.state.isUsable != true {
                Text("Connect this sensor to calibrate it.").font(.caption).foregroundStyle(Palette.inkSecondary)
            }
        }
    }

    private var troubleshooting: [String] {
        switch source {
        case .watch: ["Open Swingwright on your Apple Watch.", "Check that the watch is paired and close to your iPhone.",
                      "If sessions stop early, allow Health access on the watch."]
        case .headphones: ["Use AirPods Pro, AirPods Max, AirPods 3 or later, or Beats with head tracking.", "Wear both earbuds and connect them to this iPhone.",
                           "Allow Motion & Fitness for Swingwright in iOS Settings."]
        case .phone: ["Allow Motion & Fitness for Swingwright in iOS Settings.", "Use a snug pocket so the phone can’t slide around."]
        case .externalLeadArm, .externalTrailArm: ["Check the sensor is charged and switched on.", "Turn on Bluetooth and keep the sensor within a few metres."]
        }
    }
}

#if DEBUG
#Preview { PreviewHost { NavigationStack { DevicesView().appDestinations() } } }
#endif
