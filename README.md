# Bildtakt 0.2.2 — Composition Master Fade
macOS 14+, Xcode Command Line Tools. Run `chmod +x build.command && ./build.command` from this folder. Builds and opens Bildtakt.app. Keep 0.2.1 separately. Enable Arena Webserver / REST API. Existing JSON projects can be opened via Open.

Changes: virtual translucent Cue 000 START / STANDBY per deck. BACK from first live cue or JUMP to 000 disconnects all playing clips, cancels Auto Follow and arms first column without changing opacity or deck. CLEAR ALL independently disconnects clips without canceling Auto Follow or moving NEXT; scheduled GO may still fire. MUTE/UNMUTE uses 16 sequential Composition Master updates (audio and video; Video Opacity unchanged) over a nominal 0.8 seconds; actual duration depends on network and server latency. Reconnect waits for two matching composition snapshots, reconciles active deck, discards stale poll results and resets local playback state to unknown, first cue armed. It does not clear or trigger clips on reconnect. No automatic replay. Verify live output in Arena.

Test with disposable composition: start before Arena; confirm correct deck names and thumbnails, GO, BACK from column one, JUMP 000, deck changes preserving output, fade audio and video both ways, verify Composition Master moves and restores its previous value, CLEAR ALL during a running Auto Follow. Source syntax and shell syntax checked on Linux; macOS compilation and live integration not verified.

## 0.3 — Advanced Cue Actions (test release)
- CLEAR ALL is a single click; it preserves Auto Follow, cancels pending extra actions.
- Gear > Keyboard Shortcuts: Assign, press a key/chord; Esc cancels; remove conflicting assignment first. Defaults Space, Option-Left, Option-Return, Control-M, Up/Down. Clear All and Cancel Auto Follow unassigned. Shortcuts are local to the app, not global; text editing does not trigger playback. Modifier-only keys are not supported.
- Cue Editor > Actions: transition time (0–10 seconds, zero delay before column trigger, changes layer setting persistently); OSC (Float/Int/String/None, blank host uses Arena host, default UDP 7000); clip seek (0–1) and direction (reverse/forward/pause) via OSC; independent countdown; skip in GO sequence (JUMP still allowed). Enable OSC input in Arena for OSC actions and check the port. Delays 0–1800 sec; pending extra actions are cancelled on new cue, deck change, standby, clear, or disconnect. A packet already sent cannot be recalled. UDP has no delivery acknowledgement. Countdown does not trigger a cue.
- PJLink, attachments, MIDI and other playback modes not implemented yet. Old project JSON remains readable (optional new fields).
- macOS compilation and real Arena action tests still required. Test on a rehearsal composition.

## 0.3.1 experimental
View menu: Basic / Advanced. Master Speed uses REST, limited to 0–2× in this UI; global direction uses OSC /composition/direction (0 reverse, 2 pause, 1 forward). Enable OSC Input in Arena and match the port in connection settings. OSC send is not playback acknowledgement. Show clock is independent of clip transport. External column feedback is conservative REST polling (~2s), not WebSocket: only a newly connected single column is adopted; rapid or ambiguous changes can be missed. External launches do not execute actions. Transition defaults are captured by layer ID and saved; overrides are restored before the next Bildtakt-triggered cue. Legacy delays/countdown are retained; new ones are not offered. macOS build and Arena behavior require testing. Command-Space requires disabling Spotlight shortcut if intercepted by macOS.

## 0.3.2
Live row has translucent green fill; blue outline preserves selection when both states coincide. Thumbnail selection uses the topmost named clip from the composition response; next preview omits empty slots. Master Speed slider commits on release, 1× resets. About is a separate fitted window. Global Transport: Gear > Global Transport OSC allows per-button address/type/value mappings; the old default remains until configured. In Arena enable OSC input and use Shortcuts > Edit OSC to inspect the actual buttons. UDP delivery is not verified. Linux syntax check only; actual macOS compilation and Arena tests required.

## 0.3.3
Master Speed 0–10× with nonlinear slider and 1× reset. Global transport defaults are the three user-tested addresses with None argument; existing custom settings are preserved. Optional experimental Pulse sends integer 1 then 0 after 80 ms. Native About panel with compact resized logo credits. macOS build and Arena tests required.

## 0.3.4 — release candidate
Only UI polish: native About panel uses a transparent placeholder instead of the visible app icon (system panel may reserve space); Dock icon unchanged. GO is about one third narrower at normal window sizes, JUMP fills the freed space. Playback engine and settings unchanged. User confirmed 0.3.3 tests; verify final layout on macOS before adopting 0.3.4.
