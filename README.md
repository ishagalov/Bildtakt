# Bildtakt 0.4.3 — Stable

Native macOS theatre cue control for Resolume Arena. Created by Shagalov · (つ°ヮ°)つ♡

## Requirements and installation

macOS 14 or later; Xcode Command Line Tools; Resolume Arena with Webserver / REST API enabled. Enable OSC Input for global transport and OSC actions. From the extracted source directory, run `chmod +x build.command && ./build.command`. This builds a locally ad-hoc-signed application. It is not notarized. Keep your tested build available for performances. `UNIVERSAL=1 ./build.command` builds for Apple silicon and Intel and needs full Xcode, as does `swift test`.

## Workspace

- Welcome screen uses the existing application icon. It discovers Arena without triggering playback. Create from Running Arena becomes available after synchronization; Open Bildtakt Project opens a saved `.bildtakt` score, including offline. The User Guide is built in.
- Arena Connection has local/remote selection, hostname, REST port, OSC port and Apply & Test. Connection settings persist on this Mac. The test validates REST, not UDP delivery.
- Advanced cue actions use compact horizontal rows; OSC host/port/argument fields appear on additional rows. Basic View still executes programmed actions.
- Each REST request, thumbnails included, uses a short session with a 3-second limit and closes its connection. Stale responses are rejected and retries back off to 12 seconds. Arena > Disconnect stops all traffic. On local Arena termination, the app suspends automatic probing until a matching application launch or manual reconnect. This is a mitigation, not a confirmed fix for Arena shutdown hangs.

## Playback

GO runs NEXT; BACK returns to the preceding cue that is not skipped; JUMP runs SELECTED. Deck selection retains previous playback; GO begins the newly selected deck. Cue 000 clears clips and prepares the first runnable column. Green = LIVE, blue = selected, yellow = NEXT. MUTE/UNMUTE fades composition Master over nominally 0.8 seconds and restores its previous value. CLEAR ALL does not cancel Auto Follow. Global Transport uses configurable OSC mappings; UDP is not acknowledged. Master Speed is 0–10× with a 1× reset. Advanced actions are retained when switching modes. Keyboard shortcuts are editable and local to the application.

## Not yet implemented

AVC import, recent project list, NDI, Syphon, ScreenCaptureKit, Blackmagic SDK, MIDI, PJLink. No extra hardware is required for testing.

## Verification

0.4.3 builds on macOS 15 and passes 26 automated tests against a simulated Arena. The operator confirmed it on 27 December 2026 with Arena 7.29.0 and a large three-projector composition. GO is usually accepted in 1–2 ms, at most 101 ms were seen in 0.4.2. Arena closed normally; the cause of the 0.4.0 shutdown hang was never isolated.

Not measured yet: a remote Arena, long runs and Intel Macs. Rehearse with your own composition before a performance. Earlier stable versions: 0.4.1 on `stable/0.4.1`, 0.3.4 on `stable/0.3.4`.
