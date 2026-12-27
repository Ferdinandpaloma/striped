# Feature parity with Striped

Source: Striped's App Store page, website, support page and guides, read 2026-12-26 (Striped 1.1.2). Striped is the functional benchmark only; Swingwright's design, wording, artwork and algorithms are its own. Everything in Swingwright is free.

Status: **Done** = built and tested in simulators. **Partial** / **Missing** = see the gap. **HW** = also needs a check on real devices; nothing has had one yet.

| Striped feature (theirs: free or Premium) | Swingwright | Status | Gap or note | Priority |
|---|---|---|---|---|
| Tempo, backswing and downswing time on every swing (free) | Watch or iPhone detection | Done, HW | | |
| Chime, then spoken tempo; choose what is read (free) | Chime, speech, choice of metrics | Done, HW | | |
| Metronome: takeaway, top, impact; four full-swing paces, 2:1 short game; sounds (free) | Named paces, adjustable ratio, two sounds, 2:1 short game | Done, HW | How it sounds needs a check on devices | |
| Practice modes by club, metronome set to match (free) | 8 clubs with own targets; metronome follows the club | Done | | |
| Spoken shot labels such as "seven iron", off by default | On-device recognition of English club names, off by default | Done, HW | Never run with a real microphone | |
| Hip turn and sway (Premium) | Hip turn, turn at impact, tilt, rate, sway indicator | Done, HW | From the phone in a pocket, sway is an indicator, not a distance. Camera mode estimates it in inches, not validated | |
| Head turn, forward/back, up/down (Premium) | Head turn, nod, tilt, stability | Done, HW | Orientation only; headphones cannot measure displacement | |
| Swing plane and hand path (Premium) | Hand plane angle, estimated path figure and compact path | Done, HW | | |
| Wrist speed (Premium) | Peak wrist speed, estimated | Done, HW | | |
| Wrist rotation at impact against address | Backswing, downswing and at-impact rotation | Done, HW | | |
| Putting aid with live stroke path | Putting mode with stroke path and back-and-through balance | Done, HW | Weakest detection; short putts are the least certain | |
| Live Activity with tempo and hand path | Tempo, count, path and goal | Done, HW | System layouts not seen on a device | |
| Home and Lock Screen widgets | Last session and goal | Done, HW | Never shown by the system yet; needs the App Group in the signing profile | |
| Watch shows tempo, hand path, goal | Tempo, count, path and goal | Done, HW | | |
| Recording continues if the phone link drops; stop from either device; auto-stop after 15 min | Same | Done, HW | | |
| Coach note after each session against your usual, with a drill (Premium; 78 rules, 60 drills) | Rules against your targets and your usual range; library of 53 drills by club and measure | Done, HW | Fewer rules and drills than Striped (theirs: 78 and 60) | 3 |
| Goals in sets of 10 with levels | Seven goals in sets of ten with levels | Done, HW | | |
| Progress by club: usual range, last session, Same/Steadier/Drifting; set targets there (Premium) | Usual range, last session, trend labels, targets set in place | Done, HW | | |
| Session report: every swing and session averages (Premium) | Averages and a table of every swing | Done | | |
| Flag swing detection problems | Mark missed swings, remove false ones, tuning screen that uses both | Done, HW | | |
| Calibration how-to visual | Illustrated steps with countdown | Done, HW | | |
| Version mismatch message | Message when watch and iPhone versions differ | Done, HW | | |
| Cloud backup, account (Premium) | Backup and restore by file, no account or server | Done, HW | No automatic cloud copy, by design | |
| Device readiness screen | Sensors screen | Done, HW | | |

## Only in Swingwright
Bluetooth arm sensors for the second arm, camera pose mode with estimated hip sway, raw data export, diagnostics with a detection tuning screen, swing comparison, provenance and confidence on every number, dual-sensor sequencing, no account, no subscription.
