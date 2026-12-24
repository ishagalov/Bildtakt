# Bildtakt 0.4.0 — Product specification and independent code-review brief

Created by Shagalov · (つ°ヮ°)つ♡

## 1. Scope and provenance

Bildtakt is an independent native macOS theatre cue controller for Resolume Arena. It is designed for theatre, opera, rehearsals and live performance. Arena remains the media server and performs playback, effects, compositing and output mapping. Bildtakt controls the show sequence; it is not a video renderer or a replacement for Arena.

Repository: https://github.com/ishagalov/Bildtakt
Baseline to audit: db9621385f78b77bf06a0ab639b80886b1e6767c (0.4.0 Workspace, including validation notes).
Previous stable baseline: e6f09619aba3328676bfdf8eda2ad914eba2375f, branch stable/0.3.4.
Main and develop contain the 0.4.0 application baseline. This document may be committed after that baseline without changing runtime code.

This brief was derived from the actual GitHub source, build script and package manifest, plus the operator's reported tests and agreed product requirements. It is not a completed independent audit. Treat operator reports, observed implementation, intended behavior and proposed improvements as different evidence categories. Do not assume that a README claim proves implementation or that a successful HTTP response proves visible output.

## 2. Product priorities

- Reliability and predictability during a show take priority over features and interface decoration.
- The operator must see LIVE (last recognized cue trigger), NEXT (armed cue), and SELECTED (manual selection/edit target) independently.
- Browsing or selecting cues must not trigger content. Switching decks must preserve the preceding output until an explicit GO.
- No internet, activation server or cloud service is required for operation; local network access is needed for remote Arena.
- Keep the basic interface uncluttered; advanced actions remain executable while their editor is hidden.
- Preserve existing project compatibility and tested playback semantics. Do not rewrite the engine merely to improve code style.
- All new features must fail without interfering with the main cue engine. Never deploy an untested build directly into a performance.

## 3. Current deliverable and architecture

macOS 14+, Swift Package Manager, Swift tools version 5.9. No external package dependency is declared. Main implementation is currently concentrated in Sources/Bildtakt/BildtaktApp.swift (~500 lines, many dense statements). Imports SwiftUI, AppKit, UniformTypeIdentifiers, Network.

Package.swift defines one executable target, Bildtakt. build.command runs swift build -c release, assembles Bildtakt.app, writes Info.plist, copies Assets/Bildtakt.icns and Assets/Shagalov.png, sets version 0.4.0/build 9 and bundle identifier local.bildtakt.app, ad-hoc signs with codesign and opens the app. It allows arbitrary transport loads via ATS. No notarization, Developer ID release pipeline, CI or automated tests are established by the inspected manifest/script. Inspect the repository for any additional files rather than assuming these exist.

Main components:
- Cue, Deck, Position, Show, CueAction: data models.
- Engine: @MainActor ObservableObject; state, REST requests, synchronization, cue scheduling, global controls, persistence and connection lifecycle.
- Content: SwiftUI welcome/workspace, cue list, preview, transport bar, editing and local keyboard event monitor.
- ClipThumb: SwiftUI AsyncImage for Arena thumbnail URLs.
- ActionEditor, ConnectionProfile, ShortcutSettings, TransportSettings, UserGuide, AboutWindow: editing and supporting interface.
- ShortcutStore/KeyBinding: Codable mappings in UserDefaults.
- oscPacket, sendOSC, sendOSCPulse: OSC packet serialization and Network.framework UDP sends.

The code uses REST polling, not a WebSocket subscription. Video monitoring is not implemented in 0.4.0. No direct capture-device integration exists.

## 4. Functional specification — implemented baseline

### 4.1 Workspace and connection
On launch, display welcome screen with actual application icon (same as Dock), Create from Running Arena, Open Bildtakt Project, Arena Connection, User Guide and connection status. Automatically probe configured Arena; opening a saved project should work offline. Creating a workspace must not trigger a cue. Default REST host http://127.0.0.1:8080, OSC port 7000. Local/remote hostname and ports are configurable and persisted. Apply & Test checks REST, not delivery of UDP or actual image playback. Arena Webserver/REST API and OSC Input must be enabled as applicable.

Engine uses an ephemeral URLSession, 2 s request / 3 s resource configuration timeouts, max two HTTP connections per host, and no waitsForConnectivity. Individual URLRequest timeout is 3 s. Offline reconnect requires two matching snapshots separated by 350 ms. Polling is nominally every 2 s online, with capped offline backoff up to 12 s. NSWorkspace observes local Arena termination/launch. connectionEpoch, busy and polling gates attempt to reject stale responses. Reconnect must never replay a cue.

### 4.2 Composition, Deck and cue list
Import the current active deck columns from GET /api/v1/composition, use IDs where available, fall back to index-derived IDs. Normalize empty names and Column # to Column N. Keep cached cue data for previously visited decks and merge notes/actions by cue ID. The initial import does not enumerate every inactive deck's contents; inspect actual behavior before promising full offline score coverage.

When an operator selects a different deck, POST the deck select command, wait for the target deck to be reported active, then refresh. No connect or disconnect command should be sent just for changing a deck. Previous output should continue, even if it is from another deck. Arm the first runnable column in the new deck. GO then triggers that column. No automatic transition between acts. Selecting a cue only changes SELECTED, not LIVE or NEXT.

Cue 000 START / STANDBY is virtual, not an Arena column. BACK from the first live column or JUMP to 000 clears active clips, cancels follow/actions, resets LIVE, and arms the first runnable cue. Master remains unchanged. Cue 000 uses muted styling.

### 4.3 Playback
GO triggers NEXT; JUMP triggers SELECTED; BACK triggers the preceding column. Source currently uses the physical previous column in back(), including skipped cues; desired skip semantics need explicit review. Cue trigger checks live deck and column ID/index against the current composition before sending a POST. It validates/prepares transition actions before sending connect. On success it records last trigger, advances NEXT to the next non-skipped cue, and updates selection. HTTP acceptance is not output verification.

LIVE is green translucent, SELECTED blue (blue outline when both), NEXT yellow. Cross-deck LIVE label must survive a deck switch. The left thumbnail uses the highest occupied layer; occupancy is inferred from nonempty clip name, not from inspecting pixels. Next Cue Preview shows all detected occupied layers. Empty columns show No preview; image load failures use a film icon. This is static thumbnail monitoring, not program video.

External column feedback: compare connected column ID sets from composition snapshots; a single newly connected column in the selected deck is interpreted as external trigger, updates LIVE/NEXT and cancels previous Auto Follow/actions. No replay of that cue's auxiliary actions. Simple selection without trigger should not be treated as playback. Feedback is best effort; rapid or ambiguous changes and same-column retriggers may be missed.

### 4.4 Auto Follow and show timer
Per-cue follow time, 0 = manual, editable up to 1800 s. Schedule the next runnable cue after an accepted column trigger, with visible countdown and cancel. Cancel on new trigger, deck change, Cue 000, external trigger or lost connection. CLEAR ALL deliberately preserves Auto Follow; it may subsequently start the next cue. Do not change this operator-approved behavior silently. No follow into the next deck.

Show Running Time starts when the first runnable cue is triggered from an unstarted state (actual code tests next/live/elapsed), independent of deck transitions. Manual start/pause/resume and reset. Transport, mute and clear do not pause this clock. Review timer semantics after reset, reconnect, opening projects and wall-clock changes.

### 4.5 Global controls
MUTE/UNMUTE is not Video Opacity: it updates Composition Master, affecting audio and video. Read actual master, store previous value, send 16 sequential REST writes over a nominal 0.8 s, restore the previous level rather than forcing 100%. Clips and Auto Follow continue. Actual fade duration depends on request latency. Review partial failures, external master changes, lost connection and rapid commands.

CLEAR ALL: single click, top panel away from GO. POST disconnect-all; keep deck, NEXT and master unchanged, reset LIVE and cancel auxiliary action tasks but NOT Auto Follow.

Master Speed: nonlinear slider 0–10×; denser range around 0–2×, 1× reset, REST write on slider release. Read back current value. Global Backward/Pause/Forward use configurable OSC addresses, respectively /composition/backwards, /composition/paused, /composition/forwards. None mode sends no argument. Pulse mode sends Int 1 then Int 0 after 80 ms (operator verified it resolves held-button appearance). Int, Float, String are configurable too. UDP send completion is not an Arena acknowledgment. Global transport does not change NEXT or show clock.

### 4.6 Basic / Advanced and cue actions
View menu switches Basic/Advanced; preference persists. Both execute actions. Basic: cue name, notes, Auto Follow, core controls. Advanced: Skip in GO sequence, horizontal Actions editor with target layer, action kind, value; OSC has additional fields. Add/remove actions.
- Transition Time: per-layer override 0–10 s, applied before trigger if no delay. Capture initial per-layer transition defaults; before a subsequent cue restore defaults on previously overridden layers unless that cue has a new override. Defaults persisted with project. Last immediate override for same layer wins.
- Send OSC: destination host (blank = Arena), port, address, argument type Float/Int/String/None; supports {layer} substitution. No evidence of {layerID} substitution in current code.
- Clip Transport — Seek: normalized 0–1 position, column/layer OSC target.
- Clip Playback — Direction: reverse/forward/pause values 0/1/2, column/layer OSC target. This is not yet a verified active-clip targeting implementation.
- Skip: excluded from GO/Auto Follow sequence, remains manually selectable and JUMPable.
- Countdown Timer and delayed actions retained for backward compatibility. New countdown actions are not offered; delay is not exposed for new programming, but legacy delay can be removed. Existing tasks execute only while matching live cue/deck and online, and cancel on new cue/deck/standby/CLEAR ALL/disconnect. Preserve saved data unless an explicit migration is approved.

### 4.7 Keyboard and persistence
Local shortcuts via NSEvent monitor: GO Space, BACK Option+Left, JUMP Option+Return, MUTE Control+M, Up/Down selection; CLEAR ALL and Cancel Auto Follow unassigned by default. Assign records key code and modifiers, removes conflicts only after operator changes assignment, Escape cancels recording, repeats suppressed, reserved combinations rejected. Persist mappings, allow removal and restore defaults. Suppress trigger while editing text/settings; focus restored after closing shortcuts sheet. Not global shortcuts; macOS can intercept Command+Space. No modifier-only shortcuts.

Project .bildtakt is JSON encoded with Codable; atomic file write. Show stores decks/cues/host/transitionDefaults. Cue stores ID, name, 1-based column, notes, follow, optional actions and skip. Deck stores ID, name, 1-based index, cached cues. CueAction stores UUID, kind, layer, value, delay, address, destination, port, argumentType, argument. UserDefaults stores connection, OSC mapping, shortcuts and Basic/Advanced preference. Opening project resets transient state and reconnects. Show Lock disables cue editing and selected settings; audit exact scope, as playback is intentionally allowed. No implemented autosave, attachment import or explicit project schema version observed.

About uses native macOS panel with hidden app icon, scaled SHAGALOV logo, author and exact emoticon. Welcome uses original Dock icon. Offline English User Guide is included.

## 5. API contract to verify against installed Arena

REST prefix /api/v1. Observed calls in code:
GET /composition (decks, columns, layers, selected/connected flags, master, speed, transition.duration, clip names);
POST /composition/decks/{index}/select;
POST /composition/columns/{index}/connect;
POST /composition/disconnect-all;
PUT /composition with {"master":{"value":number}} or {"speed":{"value":number}};
PUT /composition/layers/{layer} with {"transition":{"duration":{"value":seconds}}};
GET /composition/layers/{layer}/clips/{column}/thumbnail.
OSC transport endpoints above; additional clip endpoints /composition/layers/{layer}/clips/{column}/transport/position and /transport/position/behaviour/playdirection (full prefix as in code).
Check units, enum values, 1-based indices, empty clip semantics, dynamic IDs, actual response payloads, and compatibility by Arena version. Do not infer success from endpoint names. Use https://resolume.com/docs/restapi/ and Arena's Shortcuts > Edit OSC for actual mappings. Record tested Arena/macOS versions; currently unspecified.

## 6. Known test evidence and limitations

0.3.4: operator confirmed working, retained as stable branch. Earlier 0.3.3 tests verified full speed range, None/Pulse transport, held-button fix, About and prior functions.
0.4.0: operator reported 15/16 checklist passes: Dock icon, startup without Arena, auto-discovery, create from running Arena, open saved project, User Guide, localhost, Apply & Test, settings persistence, horizontal Actions, Transition Time, Basic/Advanced, Arena restart, GO after reconnect and previous functionality.
Failed: quitting Arena while Bildtakt remains open can cause Arena to hang; closing Bildtakt then allows Arena to quit. Workaround: close Bildtakt first. Root cause not established; previous timeout/backoff/termination-observer change did not resolve it.
No specific operator confirmation for Send OSC auxiliary action, clip seek/playback, remote host connectivity, every legacy action, long-running stress, or every offline project scenario. No independently reproduced macOS build in this audit preparation. Do not label these as verified.
No .avc import, recent projects, MIDI, PJLink, live video monitors, Syphon, NDI, ScreenCaptureKit, direct Blackmagic capture, iPhone companion or signed/notarized binary in this baseline.

## 7. Independent code review — priorities and questions

P0 = risk of unintended output or failed cue; P1 = reliability, compatibility, resource leak or degraded operation; P2 = usability/maintainability. Rank based on evidence, not assumed severity. The following are review hypotheses, not confirmed bugs except the shutdown symptom.

A. Shutdown and network lifecycle (priority)
- Investigate Arena hang with both apps open using macOS Activity Monitor Sample Process/spindump on Arena and Bildtakt, Console timestamps and network connection observation. Determine whether REST polling, AsyncImage thumbnail requests, UDP, or Arena internals are involved. Reproduce in a disposable composition.
- NSWorkspace didTerminate is delivered after termination, so may be too late to prevent shutdown deadlock. Check whether polling continues during quitting; test polling disabled vs thumbnails disabled independently.
- AsyncImage uses a separate networking lifecycle from Engine.session; verify whether connection limits/timeouts/cancellation actually apply to thumbnail loads. Track outstanding tasks and release on disconnect/window closure. Avoid concluding it is the cause without isolation.
- Review stopPolling/start, observer ownership/removal, task capture and cancellation, URLSession lifetime, session.getAllTasks cancellation race, multiple WindowGroup instances, in-flight operations after host changes and app/window close.
- Verify timeout/backoff is effective and no stale asynchronous completion can set online/live or send to a new host after connection changes.

B. Cue engine and state correctness
- Inspect actor reentrancy across awaits: busy/polling/connectionEpoch do not necessarily guard all command paths. Ensure commands, sync, feedback and auxiliary tasks cannot race or duplicate triggers.
- Verify ID/index mapping after deck changes, reordered/deleted/renamed columns, duplicated IDs, schema changes, empty deck, new composition, and project reload. Index-derived fallback can misbind a cue. Consider explicit composition identity and user confirmation for mismatch.
- Check external feedback when same column is triggered again, multiple columns connected, external deck changes, standalone clip launch, and missed poll intervals. LIVE means last recognized trigger, not guaranteed actual output.
- Compare BACK behavior with Skip semantics (currently uses immediately previous physical cue); first runnable cue may not be column 1. Decide behavior when LIVE belongs to preceding deck. Confirm intended UI.
- Check Auto Follow cancellation and safety with busy commands, very short/invalid delays, connection loss, CLEAR ALL during follow, and manual external triggers. Test no unexpected trigger on reconnect or project open.

C. Transition/actions and audio/video master
- Verify per-layer transition capture in actual Arena JSON and units. Defaults keyed by layer ID or index may be stale across compositions. Test restoration after failure, partial writes, cue cancellation, manual external launch and layer reorder. Assess rollback strategy if preparation succeeds but connect fails.
- Validate actions before any mutation; examine partial success and UI reporting. Legacy delayed actions can overlap network operations; verify cancellation and live cue identity. Check exact OSC seek/playdirection mappings and whether addressing a column rather than active clip is intended.
- Verify fade behavior at Master 0%, non-100%, interruption, network failure halfway, external edits, reconnect and host change. State can diverge from actual master; propose explicit recovery rather than silently forcing level.
- Check UDP port/host validation, OSC four-byte padding, endian serialization, invalid values, Pulse ordering and rapid opposite commands. Do not promise delivery acknowledgment.

D. UI, data, build and security
- Check keyboard focus, all settings sheets (including transport settings), modal windows, shortcut conflict with menus, event repeat, multiple windows and text fields. Ensure no accidental GO while editing. Verify Show Lock scope, controls at minimum window size, scrolling and accessibility.
- Check project decode compatibility, malformed/oversized JSON, nonfinite/out-of-range cue values, duplicate IDs, file write failures, user data loss on sync or open. Add explicit schema/migration only if backward compatibility preserved. Project hosts and stored OSC destinations may be untrusted; avoid automatic unsafe operations when opening unfamiliar files.
- Review cleartext HTTP/ATS exception, network access, remote server trust, handling of arbitrary OSC destinations and project inputs. Keep secrets/private show data out of GitHub. Verify MIT license and artwork/third-party rights.
- Check build script failure behavior, clean build vs old bundle, resources, executable mode, platform/architectures, bundle ID continuity, reproducibility. Ad-hoc signing is not notarization; design separate Developer ID + hardened runtime + notarization + stapling release pipeline if needed.
- Recommend separation into testable engine, API client, state machine, persistence, OSC encoder and UI only after capturing behavior with tests. Avoid a large rewrite as the first change.

## 8. Required regression tests

Use a disposable Arena composition with at least two decks, three layers, named and unnamed columns, empty/top-empty columns, audio and video, and different default transitions. Record actual observed output and API state. Build clean on macOS 14+; record Xcode/Swift/Arena versions and architecture. Mock server tests should assert request order and absence of unexpected requests, not only UI state.

1. Launch Bildtakt first, then Arena; connect without a trigger; repeat reverse launch order.
2. Run deck A column N, switch to B, verify output stays identical and no connect/disconnect request, then GO B first runnable column.
3. Independently select a different cue; GO still runs NEXT, JUMP runs SELECTED; test LIVE/SELECTED combined styling and BACK from first cue to 000.
4. Auto Follow manual/automatic, skip, cancel, deck switch, external trigger, disconnect and CLEAR ALL preserving follow; end-of-deck behavior.
5. CLEAR ALL disconnects all clips, keeps master/deck/NEXT; standby additionally cancels follow.
6. Master fade both audio/video, restore e.g. 59.8%, confirm Video Opacity unchanged; test failure and reconnection.
7. Speed 0, 1, 2, 10 and 1× reset; global transport None/Pulse; verify release of Arena button highlight.
8. Transition overrides on several layers; next cue restores each baseline; duplicate actions, invalid layer, failed transition write, failed connect; external column change.
9. Verify OSC with packet receiver before real external equipment; test seek/direction against actual Arena mapping; test legacy delayed actions and cancellation.
10. Thumbnail fallback from upper empty layer to lower occupied layer; empty column; missing/corrupt thumbnail; deck switch during loading.
11. Hotkey assignment/persistence/conflict/repeat, all modal settings/text editors, Show Lock and minimum window geometry.
12. Save/open offline and online, older 0.2.2/0.3.4 projects, malformed project, changed composition, reconnect with no automatic playback.
13. Quit Arena while Bildtakt open; isolate pending request classes; restart Arena and test GO. Repeat at idle, during thumbnail loading, during fade and Auto Follow. Verify no leaked tasks/observers or growing memory.
14. Simulate slow HTTP, errors, malformed JSON, dropped responses, server restart and rapid operator clicks. No automatic retries of ambiguous trigger commands.
15. Confirm original icon, About and User Guide; package cleanly and verify app bundle version/resources.

## 9. Future scope — NOT current functionality

0.4.1 Video Monitor & Syphon: separate optional Window > Video Monitor, initially closed; independent 1/2/4/6/9 multiview layout, source discovery/selection, solo, no signal, reconnect, saved layout, stop all streams/release buffers on close. Default 360p/15 FPS; optional 480p/720p and 10/15/25/30 FPS. GPU downscale, bounded queues/latest-frame rendering, no unnecessary CPU readback. Do not imply downscaling received Syphon textures reduces the sender's full-resolution allocation. Monitor failures must not block cue engine. Test using local Arena generators without hardware.
Later: ScreenCaptureKit, NDI (check SDK distribution license), Blackmagic DeckLink/UltraStudio. Prefer routing active camera inputs via Arena/Syphon/NDI where feasible; verify ability to continuously monitor sources independent of program and avoid concurrent access conflicts. Direct Blackmagic SDK only after hardware/driver tests. No generic direct USB capture commitment. Additional future work: .avc import, diagnostics, MIDI Learn/PJLink/Stream Deck. Do not claim these implemented.

## 10. Deliverable requested from the reviewing agent

First read the pinned code, then produce an independent report, not a speculative rewrite:
- executive summary: readiness, most important risks, confirmed vs unverified;
- inventory of actual functionality and discrepancies with this specification;
- findings ranked P0/P1/P2 with file/function/line references, evidence, reproduction, impact, proposed minimal fix and regression test;
- root-cause investigation plan for Arena shutdown hang and any actual results;
- security/build/persistence/network review and compatibility assessment;
- test matrix with PASS/FAIL/NOT RUN and exact environment;
- prioritized implementation plan for fixes before video monitoring.

Do not modify main, delete stable versions, publish releases, or claim a build/test succeeded unless executed. If making a patch is explicitly authorized, use a separate branch, preserve existing data/behavior, provide a minimal diff and changelog, and ask operator to validate on a test composition before promotion. Source inspection alone is not a live system test.

