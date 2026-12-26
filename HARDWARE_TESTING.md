# Hardware testing

**Status: nothing here has been tested on a physical device.** Automated tests use synthetic motion only, and simulators have no motion sensors. Tick a box only after doing the step on hardware, and add a row to the results table.

## 1. Devices
- [ ] iPhone on iOS 17 or later
- [ ] Apple Watch on watchOS 10 or later, paired with that iPhone (a Series 8 / Ultra or later also covers high-rate sensors)
- [ ] Headphones with head tracking: AirPods Pro, AirPods Max, AirPods 3 or 4, or Beats Fit Pro
- [ ] Optional: a supported external arm motion sensor
- [ ] Mac with Xcode, an Apple Account added in Xcode, and a second phone filming at 120 or 240 fps for reference

## 2. Signing and installation
- [ ] In `Swingwright.xcodeproj`, set your team on the app, watch and widget targets. If the bundle identifiers are taken, change the prefix in all three and in `WKCompanionAppBundleIdentifier`.
- [ ] Turn on Developer Mode on iPhone and Apple Watch (Settings › Privacy & Security).
- [ ] Run the `Swingwright` scheme on the iPhone. The app launches and opens to onboarding.
- [ ] Run the `SwingwrightWatch` scheme on the watch once. This registers it with your team; until then the watch app cannot install.
- [ ] The watch app installs (Watch app › My Watch › Available Apps if it does not appear).
- [ ] HealthKit is accepted by the signing profile. Free teams expire after 7 days; reinstall if the app stops opening.

## 3. Pairing and permissions
- [ ] Watch shows Ready in the app with the watch app open, and Not connected with Bluetooth and Wi-Fi off
- [ ] Headphones show Ready when worn, and change state when removed or disconnected
- [ ] Motion, Health, Bluetooth and camera prompts appear only when needed, with a clear reason
- [ ] Denying each permission gives useful guidance, and the other sensors still work
- [ ] Granting it later in Settings recovers without reinstalling

## 4. Calibration
- [ ] iPhone in each placement (lead pocket, trail pocket, waistband), standing still at address: accepted
- [ ] Apple Watch and headphones: accepted
- [ ] Moving during calibration: rejected with an explanation
- [ ] Calibration is still there after relaunching

## 5. Sensor validation
Record a session, then export **JSON with raw samples**. Columns are listed in `rawFields`.

| Check | iPhone | Watch | Headphones | External |
|---|---|---|---|---|
| Rate steady (expect about 100 / 100 / 25 Hz / per vendor) | [ ] | [ ] | [ ] | [ ] |
| At rest: gyro below 0.05 rad/s, acceleration below 0.05 g | [ ] | [ ] | [ ] | [ ] |
| Gravity length within 0.02 of 1 g | [ ] | [ ] | [ ] | [ ] |
| Full swing: no clipped plateau in gyro or acceleration | [ ] | [ ] | [ ] | [ ] |
| No gaps over 0.1 s in 10 minutes | [ ] | [ ] | [ ] | [ ] |

### Attitude convention
Do this separately for every sensor. Errors here silently invert or corrupt turn metrics.
- [ ] Attitude rotates device → reference: applying it to `gravity` gives (0, 0, −1) within 0.02 in at least three different orientations
- [ ] Turning 90° clockwise seen from above changes yaw about +Z by −90° (± 5°); counter-clockwise gives +90°
- [ ] Integrating the gyro over that turn gives the same sign and size
- [ ] Watch: same results on either wrist and with the crown on either side
- [ ] Right-handed backswing shows positive hip turn; left-handed with the setting changed does too

### Clock alignment
- [ ] Hold iPhone, watch and headphones together and give one sharp rotation. Peaks agree within 20 ms (iPhone and watch) and 60 ms (headphones)
- [ ] Repeat after 30 minutes of recording. The difference has not grown by more than 10 ms
- [ ] Reported clock uncertainty covers the measured difference

## 6. Swing tests
Use a safe area with a net or at a range. Film side-on; count frames for takeaway, top and impact. Make 10 swings per cell and record *detected / made*.

| Club | Right-handed | Left-handed |
|---|---|---|
| Driver | [ ] | [ ] |
| Iron | [ ] | [ ] |
| Wedge | [ ] | [ ] |
| Pitch | [ ] | [ ] |
| Chip | [ ] | [ ] |
| Putt | [ ] | [ ] |

- [ ] At least 9 of 10 full swings detected, none counted twice
- [ ] Backswing within 60 ms and downswing within 40 ms of video, on average
- [ ] Estimated impact within 30 ms of video
- [ ] Practice swings without a ball are also detected
- [ ] Watch on the trail wrist works, with reduced confidence where appropriate
- [ ] Each sensor alone: metrics it cannot provide are missing, not zero
- [ ] Hip turn compared with video or a turn mat: note the error, no pass threshold yet
- [ ] Result, sound and haptics arrive within 3 s of the finish

## 7. False detections
Expected swings: 0. Note any that appear.
- [ ] Walking for 5 minutes
- [ ] Twenty waggles and five abandoned backswings
- [ ] Teeing up and picking up balls
- [ ] Changing clubs, moving the bag, adjusting a glove
- [ ] Waving, pointing, drinking, checking the watch
- [ ] Riding in a cart

## 8. Locked phone and interruptions
- [ ] Phone locked in the pocket for 20 minutes: swings and raw data continue without gaps
- [ ] Watch with wrist down and screen dimmed keeps recording
- [ ] Start, pause, resume and stop from the watch while the phone is locked
- [ ] Watch out of range for 2 minutes with swings: recordings arrive afterwards and are added once
- [ ] Session made on the watch with the phone switched off is imported later
- [ ] Headphones removed and put back during a session
- [ ] Incoming call, Siri, and music from another app
- [ ] Force-quit during a session: on relaunch it is closed and its swings are kept
- [ ] iPhone storage almost full: a clear message, and earlier sessions intact

## 9. Battery
One hour of practice with all sensors, starting above 80 %.
- [ ] iPhone drain: ____ %   Watch drain: ____ %   Headphones drain: ____ %
- [ ] No thermal warning; raw recording size: ____ MB (estimate about 50)
- [ ] After stopping, sensors and the workout session end (no motion or workout indicator)

## Known limits
- Impact is estimated from wrist motion. No sensor observes the ball or clubhead.
- Headphones provide head orientation only, not position, so head sway cannot be measured.
- A phone in a pocket moves with clothing and the thigh. Hip turn is an estimate.
- Hip sway is an acceleration-based indicator, not a distance.
- Each sensor has its own arbitrary heading, so only changes from address are compared.
- Putts and short chips are close to ordinary hand movement; expect more misses and false detections.
- Detection thresholds were tuned on synthetic swings and will need adjusting with real recordings.
- Raw recordings are not included in device backups. Sessions and settings are.

## Results
| Date | Tester | Devices and OS versions | Build | Sections | Outcome and issues |
|---|---|---|---|---|---|
