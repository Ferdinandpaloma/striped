# Progress

**Branch:** `develop` (`main` receives verified milestones)
**Last verified:** 2026-12-25, Xcode 27.3, iOS/watchOS 27.3 simulators

| Check | Result |
|---|---|
| `swift test` in Packages/SwingKit | 196 pass, none skipped |
| Sensor and audio tests on the iOS simulator | 61 pass, including the metronome |
| iOS + watchOS + widget simulator build | Succeeds, no compiler warnings |
| UI tests, iPhone 17 simulator | 8 pass: onboarding, record/pause/review/remove, erase, calibration, landscape, wrist sensor notice, accessibility audit (2) |
| iPhone app, simulated session | 5 swings in 42 s from all three sensors, saved and summarized; CSV written |
| Watch app, simulated session in simulator | 4 swings detected in 32 s |
| Physical devices | **Not tested** |

## Accuracy so far (synthetic data only)
Simulated swings have an idealized impact and a flat hand plane, so expect worse on real swings.

| Source | Swings found | Tempo error, median / max |
|---|---|---|
| Watch, 5 clubs | 160/160 | 1–3% / 6.8% |
| Phone: driver, wedge, pitch | 96/96 | ~10% / 14% |
| Phone: chip, putt | Disabled, hips barely move | n/a |

False detections in 60 simulated minutes of walking and handling per mode: none for full swings and putts, 0–3 for chips and pitches.

## Known limits
- Phone locked in a pocket: iOS 26+ needs workout permission to keep recording; on iOS 17–25 recording continues only while audio plays.
- Core Motion's attitude convention is resolved against gravity at run time but has not been confirmed on hardware.
- Forearm rotation assumes the watch's X axis runs along the forearm. Putting plane angle is unreliable and gets low confidence.
- Camera mode has only shown its "No camera available" screen; capture has never run on iOS.
- The watch club change and the drain at pause/stop are tested in logic only; the simulators here do not exercise a real watch link.
- Not checked: VoiceOver, Lock Screen and expanded Dynamic Island layouts, share sheet, how the chime, speech and metronome sound, Bluetooth pairing, permission prompts.
- Swing charts read only their part of a recording: 0.25 s instead of 1.4 s for a synthetic hour, debug build on a Mac.
- `AVAudioEngine` aborts the app if the system audio service stalls (seen twice in an overloaded simulator, from the swing chime). The chime and metronome use `AVAudioPlayer` instead.
- UI tests can time out when the Mac is heavily loaded or sleeps. Run them with `caffeinate -i`.
- See TASKS.md for open issues.

## Resume here
Start with item 1 of TASKS.md. Every open item needs a device.
