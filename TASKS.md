# Tasks

[FEATURE_PARITY.md](FEATURE_PARITY.md) lists features and their status. This file lists what to do next.

## Next, in order
1. Run HARDWARE_TESTING.md on real devices: the smoke test, then parts 1 to 8. Everything about accuracy waits for this.
2. Add the first real recordings as test fixtures and retune `SwingAnalytics` against them, using the marks for missed and false swings. Revisit phone-only chips and phone-only tempo confidence then.
3. Compare tempo with 240 fps video (part 17) and publish the error in PROGRESS.md.
4. Test camera mode on a device; compare its angles with a reference and its sway in inches with a tape and 240 fps video (part 18). Sway is an unvalidated estimate until then.
5. Try every screen with VoiceOver.

## Later
- More coaching rules, once real sessions show which ones help
- Sway from the camera together with watch tempo in one session, if part 18 shows it is accurate enough
- Vendor adapters for specific Bluetooth IMUs, once their services are documented and hardware is available
- Watch face complication
- Localized speech and club names (English only now)
- Battery profiling at 100 and 200 Hz

## Decided against
- **Strike sound for timing impact.** At a range the microphone would hear other golfers' shots.

## Done
- **Foundation** iOS, watchOS and widget targets, shared models, motion collection, calibration, detection, sessions, simulated sensors, watch link with backfill, clock sync, fusion, audio feedback, metrics with provenance, export, Bluetooth IMU architecture, camera pose mode
- **2026-12-26** Goals, drill library, usual ranges, wider coaching, stroke path and balance, turn and rotation at impact, spoken club names, metronome paces and sounds, widgets, path and goal on watch and Live Activity, backup and restore, storage migration, diagnostics and detection tuning, missed-swing marks on both devices, recovery from stalls, clock restarts and lost messages, 53 drills, reanalysis a minute at a time (peak 36 MB instead of 442 MB for two hours, measured on a Mac), paper look, session report in chapters with hips seen from above
