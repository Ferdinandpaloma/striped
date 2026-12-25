import SwiftUI
import SwingCore
import SwingSensors
import UIKit

/// Finds and pairs optional arm sensors. Scanning starts only from the button, because it may show the Bluetooth prompt.
struct BluetoothPairingView: View {
    private let bluetooth = BluetoothIMUManager.shared

    var body: some View {
        Page {
            Card {
                Text("Compatible sensors").font(.cardHeading)
                Text("Swingwright can only read sensors it knows how to talk to: \(bluetooth.supportedSensorNames.formatted()). Most fitness trackers and golf gadgets won’t show up here.")
                    .font(.subheadline).foregroundStyle(Palette.inkSecondary)
            }
            if !bluetooth.remembered.isEmpty { paired }
            VStack(alignment: .leading, spacing: 12) {
                SectionHeading("Nearby")
                if let problem = bluetooth.problem {
                    Card {
                        Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(Palette.caution)
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            Link("Open iOS Settings", destination: url).font(.headline).frame(minHeight: 44)
                        }
                    }
                }
                if bluetooth.isScanning, bluetooth.discovered.isEmpty, bluetooth.problem == nil {
                    HStack(spacing: 10) { ProgressView(); Text("Looking for sensors. Switch yours on and hold it close.") }
                        .font(.subheadline).foregroundStyle(Palette.inkSecondary)
                }
                ForEach(bluetooth.discovered) { sensor in
                    Card {
                        Text(sensor.name).font(.headline).foregroundStyle(Palette.ink)
                        Text(signal(sensor.signalStrength)).font(.caption).foregroundStyle(Palette.inkSecondary)
                        Menu("Pair with an arm") {
                            Button("Lead arm") { bluetooth.pair(sensor, arm: .externalLeadArm) }
                            Button("Trail arm") { bluetooth.pair(sensor, arm: .externalTrailArm) }
                        }
                        .font(.headline).frame(minHeight: 44)
                    }
                }
                if bluetooth.isScanning {
                    Button("Stop looking") { bluetooth.stopScan() }.buttonStyle(SecondaryButtonStyle())
                } else {
                    Button("Look for sensors") { bluetooth.startScan() }.buttonStyle(PrimaryButtonStyle())
                }
            }
        }
        .navigationTitle("Arm sensors")
        .navigationBarTitleDisplayMode(.inline)
        .onDisappear { bluetooth.stopScan() }
    }

    private var paired: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeading("Paired")
            ForEach(bluetooth.remembered.values.sorted { $0.arm.rawValue < $1.arm.rawValue }) { sensor in
                Card {
                    Text(sensor.name).font(.headline).foregroundStyle(Palette.ink)
                    Text(sensor.arm.displayName).font(.subheadline).foregroundStyle(Palette.inkSecondary)
                    Button("Forget this sensor", role: .destructive) { bluetooth.forget(arm: sensor.arm) }
                        .foregroundStyle(Palette.bad).frame(minHeight: 44)
                }
            }
        }
    }

    private func signal(_ strength: Int) -> String {
        strength > -60 ? "Strong signal" : strength > -80 ? "Fair signal" : "Weak signal"
    }
}
