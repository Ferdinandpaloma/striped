# Tasks

## Done
- **P0** Xcode project, iOS/watchOS/widget targets, shared models, permissions, motion collection, calibration, swing detection, tempo, session recording, simulated sensors
- **P1** Watch link with acknowledged batches and file backfill, headphone orientation, hip estimation, clock sync, fusion pipeline, disconnection recovery, audio feedback
- **P2** Metrics with provenance and confidence, coaching rules, metronome, CSV/JSON export, SwiftData store; iOS dashboards, analysis, history, settings
- **P3** Bluetooth IMU adapter architecture, camera pose mode, Live Activity

## Next, in order
1. Run HARDWARE_TESTING.md on real devices, starting with the attitude convention and clock sync checks. Everything below that depends on accuracy waits for this.
2. Record real swings (JSON with raw export) and add them as test fixtures; retune `SwingAnalytics` thresholds against them.
3. Tell the watch when the club changes mid-session (new `LinkMessage`), and send targets for every club, not just the current one.
4. Up to 1 s of watch motion can be lost at pause/stop when `CMBatchedSensorManager` is in use; drain the last batch.
5. Reduce phone-only chip errors (synthetic: 26/32 found, 5 false) or turn off phone-only chip detection as is done for putting.
6. Test the camera mode on a device; compare its angles with a reference.
7. Move the metronome off `AVAudioEngine`, or start it off the main thread, for the reason given in PROGRESS.md.
8. Accessibility pass: VoiceOver on every screen, largest text sizes.
9. Load only the needed part of a raw recording for swing charts.
10. Save sensors and duration periodically, so a session killed before its first swing keeps them.
11. Show one decimal for small angles, which now round to 0°.

## Later
- Vendor adapters for specific Bluetooth IMUs, once their services are documented and hardware is available
- Home Screen and watch face widgets
- Localized speech (English only now)
- Optional iCloud backup
- Battery profiling at 100 and 200 Hz
