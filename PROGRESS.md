# Progress

**Branch:** `develop` (`main` receives verified milestones)
**Last verified:** 2026-12-26, Xcode 27.3, iOS/watchOS 27.3 simulators

| Check | Result |
|---|---|
| `swift test` in Packages/SwingKit | 328 pass |
| Sensor and audio tests on the iOS simulator | 85 pass, including the metronome |
| iOS + watchOS + widget simulator build | Succeeds, no compiler warnings |
| Release build for iPhone and watch hardware (arm64, arm64_32), unsigned | Succeeds, no compiler warnings |
| UI tests | 25 pass: 20 flows and 5 accessibility audits over 26 screens |
| Watch and iPhone link logic run against each other | 600 random sessions with lost messages and disconnections: both sides agree afterwards, every batch arrives once |
| Upgrade of data stores from all three earlier formats | Tested with stored fixtures, nothing lost |
| Physical devices | **Not tested** |

## Accuracy so far (synthetic data only)
Measured 2026-12-25. Simulated swings have an idealized impact and a flat hand plane, so expect worse on real swings.

| Source | Swings found | Tempo error, median / max |
|---|---|---|
| Watch, 5 clubs | 160/160 | 1–3% / 6.8% |
| Phone: driver, wedge, pitch | 96/96 | ~10% / 14% |
| Phone: chip, putt | Disabled, hips barely move | n/a |

False detections in 60 simulated minutes of walking and handling per mode: none for full swings and putts, 0–3 for chips and pitches.

Hard cases added since: short putts are up to 10% off in tempo. A 0.1 s data gap over the top of the backswing gives up to 22% error, with lowered confidence. Only 4 of 6 soft half swings are found, which is a deliberate limit against false counts.

## Known limits
- Phone locked in a pocket: iOS 26+ needs workout permission to keep recording; on iOS 17-25 recording continues only while audio plays.
- iPhone and watch each run a workout during a session. Whether they coexist is unknown.
- Core Motion's attitude convention is resolved against gravity at run time but has not been confirmed on hardware.
- The club face estimate has never been compared with a real shot. On made-up golfers that fit its assumptions, 89% of its calls on single swings were right and 70% of swings got "Not sure".
- The Pro overlay has one sourced number, hip turn at impact. `swing-targets.md` lists what was left out and why.
- Forearm rotation assumes the watch's X axis runs along the forearm. Putting plane angle is unreliable and gets low confidence.
- Tempo from the iPhone alone usually has too little confidence for coaching notes.
- Exports contain the golfer's notes and swing labels.
- Not checked: VoiceOver by hand, watch large text, system-rendered widgets, Lock Screen and Dynamic Island, sounds by ear, spoken club names, camera capture, camera sway against a known distance, Bluetooth pairing, real permission prompts.
- The accessibility audit skips some findings that were checked by eye; the list and reasons are in `UITests/AccessibilityTests.swift`.
- UI tests can time out when the Mac is heavily loaded or sleeps. Run them with `caffeinate -i`.

## Resume here
Install on devices and start with the 15-minute smoke test in HARDWARE_TESTING.md. Then use the recordings for item 2 of TASKS.md.
