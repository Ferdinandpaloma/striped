# Feature parity with Striped

Source: Striped's App Store page, website, support page and guides, read 2026-12-26 (Striped 1.1.2). Striped is the functional benchmark only; Swingwright's design, wording, artwork and algorithms are its own. Everything in Swingwright is free.

Status: **Done** = built and tested in simulators. **Partial** / **Missing** = see the gap. **HW** = also needs a check on real devices; nothing has had one yet.

| Striped feature (theirs: free or Premium) | Swingwright | Status | Gap or note | Priority |
|---|---|---|---|---|
| Tempo, backswing and downswing time on every swing (free) | Watch or iPhone detection | Done, HW | | |
| Chime, then spoken tempo; choose what is read (free) | Chime, speech, choice of metrics | Done, HW | | |
| Metronome: takeaway, top, impact; four full-swing paces, 2:1 short game; sounds (free) | Adjustable ratio and pace | Partial | Named paces, second sound, automatic short-game setting | 1 |
| Practice modes by club, metronome set to match (free) | 8 clubs with own targets | Partial | Metronome follows club | 1 |
| Spoken shot labels such as "seven iron", off by default | None | Missing | On-device speech recognition | 3 |
| Hip turn and sway (Premium) | Hip turn, tilt, rate, sway indicator | Done, HW | Add hip turn at impact. Sway is an indicator, not a distance | 1 |
| Head turn, forward/back, up/down (Premium) | Head turn, nod, tilt, stability | Done, HW | Orientation only; headphones cannot measure displacement | |
| Swing plane and hand path (Premium) | Hand plane angle, estimated path figure | Done, HW | Compact path for glances | 1 |
| Wrist speed (Premium) | Peak wrist speed, estimated | Done, HW | | |
| Wrist rotation at impact against address | Backswing and downswing rotation | Partial | At-impact value | 1 |
| Putting aid with live stroke path | Putting mode | Partial | Stroke path view, back and through balance | 1 |
| Live Activity with tempo and hand path | Tempo and count | Partial | Path and goal | 2 |
| Home and Lock Screen widgets | None | Missing | | 2 |
| Watch shows tempo, hand path, goal | Tempo, count | Partial | Path and goal | 1 |
| Recording continues if the phone link drops; stop from either device; auto-stop after 15 min | Same | Done, HW | | |
| Coach note after each session against your usual, with a drill (Premium; 78 rules, 60 drills) | 12 rules, 10 drills, mostly against targets | Partial | Usual ranges, more rules and drills, drill library | 1 |
| Goals in sets of 10 with levels | None | Missing | | 1 |
| Progress by club: usual range, last session, Same/Steadier/Drifting; set targets there (Premium) | Trend chart, bests | Partial | Usual ranges and labels | 1 |
| Session report: every swing and session averages (Premium) | Session summary | Partial | Table of all measures | 2 |
| Flag swing detection problems | Remove false detections | Partial | Flag missed swings | 1 |
| Calibration how-to visual | Text and countdown | Partial | Illustrated steps | 2 |
| Version mismatch message | None | Missing | | 2 |
| Cloud backup, account (Premium) | Export only | Partial | Backup and restore by file, no account or server | 2 |
| Device readiness screen | Sensors screen | Done, HW | | |

## Only in Swingwright
Bluetooth arm sensors for the second arm, camera pose mode, raw data export, swing comparison, provenance and confidence on every number, dual-sensor sequencing, no account, no subscription.
