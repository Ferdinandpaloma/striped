# Hardware testing

**Status: nothing here has been tested on a physical device.** Automated tests use generated motion, and simulators have no motion sensors. Tick a box only after doing the step on hardware.

Equipment for the first day: iPhone 17 Pro, Apple Watch SE (watchOS 26.6.2), AirPods or Beats with head tracking, a Mac with Xcode, and a second phone that films at 240 fps.

Work from top to bottom. If a step in parts 1 to 4 fails, stop there, because the later parts depend on it.

**If a step fails**, send back:
1. The step number and what you saw.
2. Profile › Diagnostics › **Copy report**, taken while the problem is visible or right after. The report leaves out device names, notes and swing labels.
3. For anything about swings or motion: Profile › Export, that one session, format **Data with raw motion**.
4. A screenshot of the watch if the problem shows there (side button and Digital Crown together, if screenshots are on in the watch settings. During a session this also pauses the workout).

## 15-minute smoke test
Do this first, indoors, without a club. It needs parts 1 and 2.

- [ ] **S1** Open the app on the iPhone and finish setup. Turn **Simulated sensors** off in Profile. *Expect:* no simulated banner on any screen.
- [ ] **S2** Open the app on the watch and allow workouts when asked. *Expect:* "iPhone connected" under the Start button.
- [ ] **S3** On the iPhone, open Profile › Diagnostics. *Expect:* Apple Watch says Ready, iPhone says Ready.
- [ ] **S4** Start a session on the iPhone with the iron. *Expect:* the watch taps your wrist and shows a running timer within about 5 seconds.
- [ ] **S5** Leave both still for 30 seconds, then look at Diagnostics. *Expect:* sample rates near 100 Hz for both, "Last sample" under 2 seconds, missing samples near 0.
- [ ] **S6** Stand up with your hands together as if holding a club. Make 5 slow backswings, each followed by a fast downswing and a held finish, about 10 seconds apart. *Expect:* most are counted. The watch shows a tempo and taps your wrist.
- [ ] **S7** Lower your wrist for one minute, then check Diagnostics. *Expect:* the watch kept sending, largest gap under 1 second.
- [ ] **S8** End the session on the watch (turn the Crown to the second page, tap End session, confirm). *Expect:* the iPhone shows the session summary.
- [ ] **S9** Export that session as Data with raw motion and send it, whatever the result was. It answers most questions in parts 5 to 9.

## 1. Developer Mode
- [ ] **1.1** iPhone: Settings › Privacy & Security › Developer Mode, turn it on and restart. *Expect:* a confirmation after the restart. If the entry is missing, connect the iPhone to the Mac with a cable and open Xcode › Window › Devices and Simulators once.
- [ ] **1.2** Watch: Settings › Privacy & Security › Developer Mode, turn it on, restart and confirm. *Known problem:* the watch last reported Developer Mode as **disabled**. If the entry is missing, open Devices and Simulators in Xcode while the watch is unlocked, on your wrist and near the iPhone, then look again.

*Look at:* Xcode › Devices and Simulators. *Send:* the exact message shown there for the watch.

## 2. Signing and installation
- [ ] **2.1** Copy `Config/Local.xcconfig.example` to `Config/Local.xcconfig` and enter your team ID (Xcode › Settings › Accounts). The file is ignored by git.
- [ ] **2.2** Select the `Swingwright` scheme and the iPhone, then run. *Expect:* the app opens. Health and App Groups must be accepted by the signing profile. If the bundle identifiers are taken, change the prefix in `project.yml` for all three targets and in `WKCompanionAppBundleIdentifier`, then run `xcodegen generate`.
- [ ] **2.3** Select the `SwingwrightWatch` scheme and the watch, then run. *Expect:* the app opens on the watch. The first connection can take several minutes. *Known problem:* the Wi-Fi tunnel to the watch timed out. Try in this order:
  1. Watch on its charger, unlocked, next to the iPhone. iPhone connected to the Mac by cable.
  2. Mac, iPhone and watch on the same Wi-Fi network. No VPN on Mac or iPhone, no guest network.
  3. Turn Bluetooth off and on again on the iPhone, then restart the watch.
  4. Quit Xcode and open it again.
- [ ] **2.4** If 2.3 keeps failing: open the Watch app on the iPhone › My Watch › Available Apps and install Swingwright from there. The watch must have Developer Mode on and must be registered with your team.
- [ ] **2.5** Add a Swingwright widget to the Home Screen and one to the Lock Screen. *Expect:* "No swings yet", or your last real session. Never simulated numbers.

*Send:* the full Xcode error text. A free team's apps stop opening after 7 days and must be installed again.

## 3. iPhone and watch connection
- [ ] **3.1** Open both apps. *Expect:* "iPhone connected" on the watch. In Diagnostics the watch is Ready, and its source details agree.
- [ ] **3.2** Close the watch app and start a session on the iPhone. *Expect:* the watch app opens by itself and joins. This needs workout permission on both devices.
- [ ] **3.3** End it, then start a session on the watch. *Expect:* the iPhone switches to the running session.
- [ ] **3.4** Pause and resume from each side, and from the watch with side button and Digital Crown together. *Expect:* both sides agree within 2 seconds.
- [ ] **3.5** Change the club on the iPhone during a session. *Expect:* the watch shows the new club.
- [ ] **3.6** Turn workouts off for Swingwright (watch Settings › Health › Apps) and start on the watch. *Expect:* recording starts anyway and the watch shows "Keep wrist raised". Turn workouts on again afterwards.

*Look at:* Diagnostics › Apple Watch › Status and Source details. *Send:* the report, and which side was wrong.

## 4. Headphone motion
- [ ] **4.1** Wear the headphones and open Diagnostics. *Expect:* Headphones say Ready. The motion permission prompt appears once.
- [ ] **4.2** Start a session and turn your head for 20 seconds. *Expect:* a steady sample rate, probably about 25 to 50 Hz. Write down what you see: ____ Hz.
- [ ] **4.3** Take the headphones off and put them back on during the session. *Expect:* Reconnecting, then Recording, without ending the session.

*Look at:* Diagnostics › Headphones. *Send:* the report and the headphone model.

## 5. Each sensor by itself
Record one minute of standing still, then five practice swings, once for each sensor.

- [ ] **5.1 Watch only** (iPhone on a table, no headphones). *Expect:* tempo, wrist and hand path. Hip and head are shown as missing, never as zero.
- [ ] **5.2 iPhone only** (front pocket, watch app closed). *Expect:* full swings are found from hip turn. Chips and putts are not, and the app says so.
- [ ] **5.3 Headphones only** (iPhone on a table). *Expect:* samples arrive but no swings are counted, because head motion cannot identify one.

| At rest | Watch | iPhone | Headphones |
|---|---|---|---|
| Sample rate, Hz (expect about 100 / 100 / 25 to 50) | ____ | ____ | ____ |
| Missing samples after 1 minute | ____ | ____ | ____ |
| Largest gap (expect below 100 ms) | ____ | ____ | ____ |

*Send:* the raw export of all three sessions, even when they look right.

## 6. Calibration
- [ ] **6.1** Calibrate the iPhone in each pocket and at the waistband, standing still at address. *Expect:* accepted.
- [ ] **6.2** Calibrate the watch and the headphones. *Expect:* accepted. The watch shows "Calibrating" and counts no swing.
- [ ] **6.3** Move during a calibration. *Expect:* rejected with an explanation.
- [ ] **6.4** Quit and reopen the app. *Expect:* the calibrations are still there.

*Look at:* Diagnostics › Calibrated, Calibration quality, Movement while calibrating.

## 7. Sensor orientation
A mistake here silently reverses or distorts turn figures, so this comes before any judgement of swing numbers. The app cannot check it for you: record the movements and send the raw export.

- [ ] **7.1** Record one session with watch, iPhone and headphones held together in one hand, screens up. Hold still for 5 seconds between the movements: turn 90° to the left (counter-clockwise from above), back again, tip forward 90°, back again, roll right 90°, back again. Write down the order.
- [ ] **7.2** Set the iPhone in your lead pocket and make three slow backswing turns, stopping at the top. *Expect:* if a swing is counted, its hip turn in the backswing is positive.
- [ ] **7.3** Repeat 7.1 with the watch on the other wrist and with the Crown on the other side, changing both settings.

*Checked from the export:* the attitude applied to gravity gives (0, 0, −1) within 0.02. The left turn is +90° about vertical within 5°. The gyro added up over the turn agrees in sign and size.

## 8. Time sync
- [ ] **8.1** Hold watch, iPhone and headphones together and give three sharp twists, 5 seconds apart. *Expect, from the export:* peaks within 20 ms for watch and iPhone, within 60 ms for headphones.
- [ ] **8.2** Repeat after 30 minutes in the same session. *Expect:* the difference grew by less than 10 ms.

*Look at:* Diagnostics › Clock offset and Clock uncertainty (expect below 30 ms while connected). *Send:* the raw export and the time of each twist.

## 9. Full swings
Use a range or a net, with nobody near you. Film from the side at 240 fps for part 17.

- [ ] **9.1** 10 swings with an iron, 10 with a wedge, 10 with the driver. Write down made / counted: iron ____, wedge ____, driver ____.
- [ ] **9.2** *Expect:* sound, haptic and tempo arrive within 3 seconds of the finish. The watch shows the hand path once the iPhone has worked it out.
- [ ] **9.3** Haptics feel different: a rising pattern when the tempo is on target, a falling one when it is off, a single click when a swing has no tempo.
- [ ] **9.4** When a swing is not counted, mark it as missed straight away: on the watch, turn the Crown to the second page and tap Missed a swing. The iPhone has the same button. Remove swings that were none.
- [ ] **9.5** Things that must not count, 2 minutes each: walking, waggles, picking up balls, changing clubs, drinking.

*Look at:* Diagnostics › Detection events. Each rejected movement names the check that failed, with its value and limit. *Send:* the raw export and your counts.

## 10. Chips and putts
- [ ] **10.1** 10 chips, 10 pitches and 10 putts, each with its own club setting, wearing the watch. Made / counted: chip ____, pitch ____, putt ____. *Expect:* more misses and false counts than with full swings.

*Send:* the raw export of each.

## 11. Audio
- [ ] **11.1** Chime and spoken tempo play through the headphones, and through the iPhone speaker without them.
- [ ] **11.2** Music from another app keeps playing and becomes quieter during speech.
- [ ] **11.3** The metronome keeps time for 5 minutes, also while swings are being counted.
- [ ] **11.4** A phone call or Siri interrupts the session. *Expect:* sound returns afterwards, and recording continued.

## 12. Locked screen
- [ ] **12.1** Lock the iPhone, put it in your pocket and make 5 swings. *Expect:* they are counted and announced.
- [ ] **12.2** Look at the Lock Screen and the Dynamic Island. *Expect:* swings, tempo, hand path, and the goal's set of ten if you chose a goal.
- [ ] **12.3** Watch with the wrist down for 5 minutes between swings. *Expect:* nothing is lost. Diagnostics shows no gap over 1 second.

## 13. Background
- [ ] **13.1** Use another app for 5 minutes during a session. *Expect:* swings are still counted. This needs workout permission on the iPhone.
- [ ] **13.2** With the session running on both devices, check that neither ends the other's workout. *Expect:* the workout symbol stays on the watch face. The iPhone and the watch each run a workout of their own, and this combination has never been tried.
- [ ] **13.3** Force-quit the iPhone app during a session and open it again. *Expect:* the session is closed and its swings are kept.

## 14. Disconnect and reconnect
- [ ] **14.1** Leave the iPhone behind and walk out of range. Make 5 swings, stay away for 5 minutes, then return. *Expect:* the watch shows "Saving on watch", then "Sending to iPhone". The swings are added once each.
- [ ] **14.2** Turn the iPhone off. Record a short session on the watch and end it. Turn the iPhone on and open the app. *Expect:* the session appears within a few minutes.
- [ ] **14.3** Start a workout in another app on the watch during a session. *Expect:* Swingwright shows "Keep wrist raised", because only one workout can run.
- [ ] **14.4** Turn Bluetooth and Wi-Fi off on the iPhone, start a session on it, then start one on the watch too. Turn both on again. *Expect:* within about 30 seconds the watch joins the iPhone's session. What it recorded before appears as a session of its own. Ending on the iPhone ends both.

*Look at:* the watch's second page. *Send:* the report from before and after reconnecting.

## 15. Battery
One hour with watch, iPhone and headphones, starting above 80 %.
- [ ] **15.1** Used: watch ____ %, iPhone ____ %, headphones ____ %.
- [ ] **15.2** After ending the session, the workout symbol disappears from the watch.
- [ ] **15.3** A forgotten session ends itself after about 15 minutes without a counted swing. A forgotten pause ends after an hour. When detection finds nothing at all, marking a missed swing restarts that time on both devices.

## 16. Export
- [ ] **16.1** Export one session in every format and open the files on the Mac.
- [ ] **16.2** Note the size of the raw export for one hour: ____ MB.

## 17. Accuracy against slow-motion video
- [ ] **17.1** Film 10 swings from the side at 240 fps, with the iPhone screen in view at the start so the swings can be matched. For each swing, count frames from takeaway to top and from top to impact. One frame is 4.2 ms.
- [ ] **17.2** Compare with the app's backswing and downswing times. Write down the difference for each swing, with its sign.

There is no pass mark yet. These figures are the first real accuracy data the app will have.

## 18. Camera sway
Not tried on a device yet. Stand the iPhone on a tripod straight in front of the ball, facing your chest, at hip height and level, about 3 m away, so that you are in view from head to feet. Use bright light, which the 60 fps capture needs. Enter your height in Profile first.
- [ ] **18.1** Practice › Open camera mode › record a swing. *Expect:* you can follow the spoken prompts without seeing the screen: stand up straight, then swing when ready. The review shows sway at the top and at impact in inches.
- [ ] **18.2** Without a height, or without standing up straight first, *expect* an explanation and no inches.
- [ ] **18.3** Still test: turn back and through slowly with your hips against a chair or wall that stops them sliding, 3 times. *Expect:* close to 0 in. Sway: ____ / ____ / ____ in.
- [ ] **18.4** Known movement: mark 2 in and 4 in from your address position on a doorframe or with a tape. Make slow swings in which your hips move to a mark at the top, 3 times each. Shown at 2 in: ____ / ____ / ____. At 4 in: ____ / ____ / ____.
- [ ] **18.5** Repeat 18.4 with the phone about 1 m further away. *Expect:* the same inches. If they change with distance, the scale is wrong.
- [ ] **18.6** Direction: moving away from the target reads "away", toward it "toward". The outlines slide the same way. Repeat with the other handedness setting and a mirrored swing.
- [ ] **18.7** Film 10 full swings at 240 fps from next to the phone, with a tape measure or stick of known length at your hips' distance. Compare hip movement at the top and at impact with the app, and write down each difference with its sign.

*Send:* the measured and shown values, your distance and the light. There is no pass mark yet: until 18.4 and 18.7 are done, sway in inches is an unvalidated estimate.

## 19. Club face estimate
Nothing about the face has been checked on a real swing. The watch feels the forearm, not the club. The impact time error behind "Not sure" (about 6 ms) comes from simulated swings.
- [ ] **19.1** Hit 10 or more shots with one iron, watch on the lead wrist. Mark in the app where each ball started, not where it curved. Include some that start left and right. *Expect:* "Calibrated from … marked shots", or a message that the marks do not follow your wrist rotation. Which: ____
- [ ] **19.2** With a launch monitor that measures face angle directly: hit 40 shots with one club. Mark only the first 10 in the app. Write down the monitor's face angle for the other 30 before looking at the app's calls.
- [ ] **19.3** Without a monitor: put an alignment stick a few yards ahead on the target line and have someone note the start side of 30 unmarked shots.
- [ ] **19.4** For those 30, count open and closed calls that were right: ____ of ____. "Not sure": ____. Always guessing your most common result would have been right: ____ of 30.

*Pass:* at least 80% of open and closed calls are right, and that beats always guessing the most common result. *Send:* "Data with raw motion" and the measured list. Until this passes, treat the face as a guess even when it is calibrated.

## Collecting real swings and tuning
1. Keep **Keep raw recordings** on. Record one club per session, 20 to 30 swings, in one place.
2. During the session, mark every missed swing at once and remove every false one. These marks are what tuning is judged by.
3. Record 5 minutes of ordinary behaviour between shots with no swings at all, as a separate session.
4. Open Profile › Diagnostics › **Tune swing detection** and pick the session. Run it with the current values first and read why movements were rejected.
5. Change one limit at a time, starting with the check that rejected real swings. Look at missed swings now found, and at removed swings still found.
6. Try the same values on the session from step 3 and on another day's session. Save only if both improve or stay the same. Values that fit a single session are usually wrong for the next one.
7. Export the sessions as Data with raw motion and send them with your counts. They become test recordings, so later changes can be checked against real swings.

## What the Apple Watch SE cannot provide
- **High-rate motion.** The 200 Hz batched stream needs a Series 8, an Ultra or later. The SE records at about 100 Hz through a different path in the app, which the tests above check for the first time. Peak rates and impact timing are coarser.
- **Always On display**, except on the SE 3. The screen goes dark with the wrist down, and recording should continue. The dimmed layout can only be checked on another watch.
- **Double tap**, except on the SE 3. The app does not use it.

## Known limits
- Impact is estimated from wrist motion. No sensor sees the ball or the club head.
- Headphones give head orientation, not position, so head sway cannot be measured.
- A phone in a pocket moves with clothing and thigh. Hip turn is an estimate. Hip sway is a push indicator, not a distance. Sway in inches comes only from camera mode, as an estimate.
- Camera sway needs a camera that faces your chest and takes its scale from your height. A camera at an angle reads too little.
- Each sensor has its own arbitrary heading, so only changes from address are compared.
- Detection limits were chosen with generated swings and will need changes.

## Results
| Date | Devices and OS versions | Build | Parts | Outcome and issues |
|---|---|---|---|---|
