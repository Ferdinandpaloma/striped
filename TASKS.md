# Tasks

## Done
- **P0** Xcode project, iOS/watchOS/widget targets, shared models, permissions, motion collection, calibration, swing detection, tempo, session recording, simulated sensors
- **P1** Watch link with acknowledged batches and file backfill, headphone orientation, hip estimation, clock sync, fusion pipeline, disconnection recovery, audio feedback
- **P2** Metrics with provenance and confidence, coaching rules, metronome, CSV/JSON export, SwiftData store; iOS dashboards, analysis, history, settings
- **P3** Bluetooth IMU adapter architecture, camera pose mode, Live Activity
- **Follow-ups** Club changes and all club targets reach the watch; last motion batch drained at pause/stop; phone-only chip detection off, with a notice; metronome on `AVAudioPlayer`; automated accessibility audit; ranged raw reads for charts; periodic session saves; one decimal for small angles

## Next, in order
1. Run HARDWARE_TESTING.md on real devices, starting with the attitude convention and clock sync checks. Everything below that depends on accuracy waits for this.
2. Record real swings (JSON with raw export) and add them as test fixtures; retune `SwingAnalytics` thresholds against them. Revisit phone-only chips then.
3. On a real watch: change clubs mid-session, and confirm no motion is missing around pause and stop.
4. Test the camera mode on a device; compare its angles with a reference.
5. Try every screen with VoiceOver. The automated audit covers labels, contrast, text size and target size on eight screens only.

## Later
- Vendor adapters for specific Bluetooth IMUs, once their services are documented and hardware is available
- Home Screen and watch face widgets
- Localized speech (English only now)
- Optional iCloud backup
- Battery profiling at 100 and 200 Hz
