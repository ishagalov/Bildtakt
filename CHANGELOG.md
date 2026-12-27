# Changelog

## 0.4.3 — Preview by projector

Operator test on 27 December 2026 with Arena 7.29.0 and a large three-projector composition: works as expected, also after adding a layer group. All 26 automated tests passed. Arena's log shows no crash; it closed twice within about 1.1 seconds.


- With layer groups in Arena, the preview shows one column per group, layers stacked as in Arena. The columns start in Arena's order, bottom group first. Arrows move them; the order is saved in the project.
- An empty layer is a thin line, so every layer keeps its place without taking room.
- Size slider and Fit All. The choice is remembered on this Mac.
- `fx` marks active effects on a clip, layer or group. Arena's own Transform is not counted.
- Layers outside groups have their own column. Compositions without groups keep the single row.

## 0.4.2 — Faster GO

Operator measurement on a large composition: GO is usually accepted in 1–2 ms, at most 101 ms.

- GO no longer downloads the whole composition. Right before the trigger, Bildtakt reads only the cue's own column and checks its ID. The protection against a changed deck or moved column stays.
- The status line shows the time from GO to Arena's reply.
- Large compositions: every second Bildtakt reads only the columns. The whole composition is read after a change, and otherwise every 10 to 30 seconds. Columns and decks changed in Arena are recognized within about a second, without slowing GO. New clips and thumbnails may appear later.
- After a refused GO, Bildtakt reads Arena at once.

## 0.4.1 — Stability

Verification
- Built on macOS 15 with Swift 6.1.2 (Apple silicon). All 20 automated tests passed against a simulated Arena.
- Operator test on 27 December 2026 with Arena 7.29.0: works as expected.
- Arena's log shows three complete shutdowns that day, each within about 0.5 seconds. The cause of the 0.4.0 shutdown hang was never isolated, so keep watching it.
- Not measured: GO latency on a large composition, remote Arena, long runs, Intel Macs.

Playback safety
- A short connection loss no longer moves NEXT back to the first cue. One failed poll is tolerated. **This changes a rule set in 0.2.2.**
- An uncertain trigger keeps NEXT. If Arena did start the column, the next poll recognizes it.
- Invalid action values are marked in the editor. At GO they stop only that cue, with a reason, and the app stays online.
- A project is kept when Arena has a different composition open. Playback stays blocked until the operator decides.
- Hotkeys work only in the main window, never behind a sheet, panel or popover. One main window only.
- GO works during a Master fade. Refused commands say why.
- BACK passes over skipped cues.
- A trigger no longer moves the editor while text is being typed. Esc leaves the text.

Arena
- Every request closes its connection. Thumbnails use the same path, two at a time. Mitigation for the shutdown hang, not a confirmed fix.
- Arena > Disconnect releases Arena without closing the show.
- One composition download per GO instead of two. Parsing no longer runs on the main thread.
- Clip Playback sends Pause = 1, Forward = 2. The older order can be chosen in Global Transport OSC.
- New OSC actions start with the configured Arena port. Float values accept a decimal comma.

Master and transitions
- The level before MUTE survives an interrupted fade and a restart.
- Layer transition times changed in Arena are respected unless a cue has overridden them.

Projects
- Save, Save As, New from Arena, unsaved-changes and quit warnings, safety copy of unsaved work.
- Decks can be viewed offline. The active deck is saved.
- Column names follow Arena until renamed in Bildtakt. `#` shows the column number.
- Files from 0.4.0 open. Missing fields take defaults.

Internal
- Source split into files, unused functions removed, tests and a macOS build workflow added.
- The build script replaces the old app only after a complete build.

## 0.4.0 — Workspace (user-tested, known shutdown issue)
- Welcome screen with existing Dock icon and offline project opening.
- Persistent local/remote Arena connection settings and REST validation.
- Built-in English user guide and compact horizontal Advanced Actions editor.
- Bounded REST requests, retry backoff, local Arena termination/launch observation.
- User confirmed 15/16 checklist items. Arena may still hang on exit until Bildtakt is closed; close Bildtakt first.
- Video monitoring and .avc import remain future work.

## 0.3.4 — User-tested stable baseline
- Operator button proportions and About polish.
- All previously verified 0.3.3 functions retained, including 0–10× speed and OSC Pulse transport.

## 0.3.3
- Master Speed full range, verified global transport OSC addresses, optional pulse, native About.
