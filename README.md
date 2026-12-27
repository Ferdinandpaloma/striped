# Swingwright

A free, native iOS and watchOS golf swing analysis app. Practice sessions are recorded with an Apple Watch, motion-capable headphones and an iPhone in your pocket, in any combination, and analyzed on the device. There are no accounts, ads, subscriptions or servers.

> No sensor feature has been validated on physical hardware yet. See [HARDWARE_TESTING.md](HARDWARE_TESTING.md) and [PROGRESS.md](PROGRESS.md).

## Hardware
| Device | Measures |
|---|---|
| iPhone (iOS 17+) in a front pocket or at the waist | Estimated hip turn, tilt, sway indicator |
| Apple Watch (watchOS 10+) | Tempo, wrist rotation, estimated speed, hand path and plane |
| AirPods or Beats with motion sensors | Head orientation relative to address (not position) |
| Optional Bluetooth IMU | The second arm |
| Optional iPhone on a tripod | 2D body-pose estimates and hip sway in inches, scaled from your height; not validated yet (separate mode) |

Only an iPhone is needed to explore the app: simulated sensors run full, clearly labelled demo sessions.

## Build
Requires Xcode 27 or later. The generated project is committed.

```sh
open Swingwright.xcodeproj          # scheme "Swingwright" includes the watch app and widgets
cd Packages/SwingKit && swift test  # core algorithms, on the Mac
```
To install on a device, copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and enter your team ID; git ignores that file. If the bundle identifiers are taken, change them in `project.yml` and run `xcodegen generate`. Keep the watch app's identifier and `WKCompanionAppBundleIdentifier` prefixed by the iPhone app's.

## Architecture
```
MotionSource (watch, headphones, phone, BLE, simulated) ─ batches on the iPhone clock
      └─ PracticeController ─ SwingPipeline ─ SwingDetecting → SwingAnalyzing → SwingRecord
                 ├─ SessionStoring (SwiftData + raw motion files)
                 ├─ FeedbackDelivering (chime, speech, watch haptics)
                 └─ Coaching (offline rules)
```
`Packages/SwingKit` holds the modules, which depend only on the contracts in `SwingCore`. `App/`, `Watch/` and `Widgets/` hold the interfaces. Raw recordings are kept, so sessions can be reanalyzed when data arrives late or algorithms improve.

Every metric is labelled measured, calculated or estimated and carries a confidence. A metric whose sensor was missing is shown as unavailable. Impact time is always an estimate.

## Features
Tempo and timing, wrist, hip and head measurements, estimated hand path, stroke path for putting, coach notes with drills, goals in sets of ten, usual ranges per club, metronome, spoken results and club names, Live Activity and widgets, session reports, swing comparison, export, file backup, and diagnostics for tuning detection. [FEATURE_PARITY.md](FEATURE_PARITY.md) has the status of each.

See [AGENTS.md](AGENTS.md) for conventions and commands, and [TASKS.md](TASKS.md) for the backlog.
