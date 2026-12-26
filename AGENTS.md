# Swingwright conventions

Free, local-first iOS 17+ / watchOS 10+ golf swing analysis. No accounts, ads, purchases, analytics SDKs or third-party dependencies.

## Layout and ownership
Owners are roles used when several agents work at once.

| Path | Role | Owner |
|---|---|---|
| `Packages/SwingKit/Sources/SwingCore` | Models, contracts, codecs. Change only via the lead | Lead |
| `Packages/SwingKit/Sources/SwingSession` | Live pipeline, `PracticeController` | Lead |
| `project.yml`, `Config/`, `*.xcodeproj`, `Package.swift`, `App/AppEnvironment.swift` | Project and composition | Lead |
| `App/` (except below), `Widgets/`, `Shared/` | iOS UI, Live Activity | Agent 1 |
| `Watch/`, `SwingCamera`, `App/Features/Camera` | watchOS app, Vision pose mode | Agent 2 |
| `SwingSensors`, `SwingAudio` | Hardware adapters, clock sync, audio | Agent 3 |
| `SwingAnalytics` | Detection, metrics, calibration, coaching | Agent 4 |
| `SwingSimulation`, `SwingStore`, `HARDWARE_TESTING.md` | Synthetic data, persistence, export, QA | Agent 5 |

Each package target owns its matching `Tests/<Target>Tests` directory.

## Rules
- Targets depend on `SwingCore` only; `SwingSession` and the apps compose them through protocols.
- Reference frame: Z up. `Quaternion` rotates device → reference. rad, rad/s, g, seconds internally; degrees only in `Metric`.
- All timestamps past a `MotionSource` are on the iPhone monotonic clock.
- Unavailable metrics are absent, never zero. Every `Metric` carries provenance and confidence. Impact is always estimated. Headphones give orientation, never position.
- Simulated data sets `isSimulated` and is labelled in the UI.
- Tunable thresholds live in documented configuration structs.
- A released SwiftData schema version never changes; add a new version and a migration stage (`SwingStore/Schema.swift`).
- Stored detector reason names and `Codable` keys are permanent. Additions are optional or have defaults.
- Swift 6 language mode, no warnings. Public API only; no private frameworks.

## Commands
```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer   # if xcode-select points elsewhere
cd Packages/SwingKit && swift test [--filter SwingAnalyticsTests]
xcodegen generate                                                  # only after editing project.yml
xcodebuild -project Swingwright.xcodeproj -scheme Swingwright -destination 'generic/platform=iOS Simulator' -derivedDataPath build/DD build
```
UI tests: `caffeinate -i xcodebuild test -project Swingwright.xcodeproj -scheme Swingwright -destination 'platform=iOS Simulator,name=iPhone 17' -derivedDataPath build/DD`. Debug launch arguments are listed in `App/Shell/LaunchOptions.swift`; the watch app takes `-simulatedSession`.

`App/`, `Watch/`, `Widgets/`, `Shared/` and `UITests/` are synchronized folders: new files need no project change.

## Git
Work on `develop`; `main` receives verified milestones. Atomic conventional commits, never force-push. Agents commit only on their own worktree branch; the lead merges into `develop` and pushes.
