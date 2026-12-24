# Bildtakt 0.4.0 — Workspace (user-tested, known shutdown issue)

Native macOS theatre cue control for Resolume Arena. Created by Shagalov · (つ°ヮ°)つ♡

## Requirements and installation

macOS 14 or later; Xcode Command Line Tools; Resolume Arena with Webserver / REST API enabled. Enable OSC Input for global transport and OSC actions. From the extracted source directory, run `chmod +x build.command && ./build.command`. This builds a locally ad-hoc-signed application. It is not notarized. Keep the tested 0.3.4 build available for performances.

## Workspace

- Welcome screen uses the existing application icon. It discovers Arena without triggering playback. Create from Running Arena becomes available after synchronization; Open Bildtakt Project opens a saved `.bildtakt` score, including offline. The User Guide is built in.
- Arena Connection has local/remote selection, hostname, REST port, OSC port and Apply & Test. Connection settings persist on this Mac. The test validates REST, not UDP delivery.
- Advanced cue actions use compact horizontal rows; OSC host/port/argument fields appear on additional rows. Basic View still executes programmed actions.
- REST uses an ephemeral session with request/resource timeouts, limited concurrent requests, stale response protection and capped retry backoff. On local Arena termination, the app suspends automatic probing until a matching application launch or manual reconnect; thumbnail requests stop when offline. This is a mitigation, not a confirmed fix for Arena shutdown hangs.

## Playback

GO runs NEXT; BACK returns to the preceding cue; JUMP runs SELECTED. Deck selection retains previous playback; GO begins the newly selected deck. Cue 000 clears clips and prepares the first runnable column. Green = LIVE, blue = selected, yellow = NEXT. MUTE/UNMUTE fades composition Master over nominally 0.8 seconds and restores its previous value. CLEAR ALL does not cancel Auto Follow. Global Transport uses configurable OSC mappings; UDP is not acknowledged. Master Speed is 0–10× with a 1× reset. Advanced actions are retained when switching modes. Keyboard shortcuts are editable and local to the application.

## Not yet implemented

AVC import, recent project list, NDI, Syphon, ScreenCaptureKit, Blackmagic SDK, MIDI, PJLink. No extra hardware is required for 0.4.0 workspace testing.

## Verification

Swift source syntax and shell syntax checked on Linux. User testing confirmed 15 of 16 checklist items, including offline project opening, automatic connection, reconnect and GO, and the previous 0.3.4 functionality. Known issue: Arena may hang on exit while Bildtakt is open; closing Bildtakt allows Arena to finish exiting. Close Bildtakt first as a workaround. The fully tested 0.3.4 baseline remains available in the `stable/0.3.4` branch. Video monitoring is planned for 0.4.1 and is not included here. Never first test a new version on a live performance.
