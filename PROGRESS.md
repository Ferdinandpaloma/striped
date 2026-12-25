# Progress

**Branch:** `develop` (`main` receives verified milestones)
**Last verified:** 2026-12-25, Xcode 27.3, iOS/watchOS 27.3 simulators

| Check | Result |
|---|---|
| `swift test` in Packages/SwingKit | 189 pass, none skipped |
| iOS + watchOS + widget simulator build | Succeeds, no compiler warnings |
| Watch app, simulated session in simulator | 4 swings detected in 32 s |
| Physical devices | **Not tested** |

## Accuracy so far (synthetic data only)
Simulated swings have an idealized impact and a flat hand plane, so expect worse on real swings.

| Source | Swings found | Tempo error, median / max |
|---|---|---|
| Watch, 5 clubs | 160/160 | 1–3% / 6.8% |
| Phone: driver, wedge, pitch | 96/96 | ~10% / 14% |
| Phone: chip | 26/32, 5 false | 12% / 20% |
| Phone: putt | Disabled, hips barely move | n/a |

False detections in 60 simulated minutes of walking and handling per mode: none for full swings and putts, 0–3 for chips and pitches.

## Known limits
- Phone locked in a pocket: iOS 26+ needs workout permission to keep recording; on iOS 17–25 recording continues only while audio plays.
- Core Motion's attitude convention is resolved against gravity at run time but has not been confirmed on hardware.
- Forearm rotation assumes the watch's X axis runs along the forearm. Putting plane angle is unreliable and gets low confidence.
- Camera mode has not been run on iOS.
- See TASKS.md for open issues.

## Resume here
Start with item 1 of TASKS.md. With no hardware at hand, start with item 3.
