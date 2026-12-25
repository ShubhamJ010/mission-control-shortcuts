# ADR 0002: Recover Dock autohide latch with a silent preference pulse

- Status: Accepted
- Date: 2026-11-19
- Supersedes: none

## Context

On macOS 27, Mission Control exits sometimes leave a blank strip at the bottom
of the screen while Dock autohide is on. `NSScreen.visibleFrame` reports a
reservation of roughly 113–118 pt even though Dock is hidden. Toggling Dock
autohide off and on with Option-Command-D clears the gap.

The exact Dock-to-WindowManager failure is not observable from MCSC. Logs show
the gap and Mission Control transitions, but do not prove which internal Dock
message was missed. Repeated Dock restarts did not reliably clear the gap and
could visibly disrupt the desktop.

## Decision

When autohide is enabled and screen geometry shows a latch, MCSC silently
pulses Dock autohide off then on through System Events AppleEvents. MCSC does
not restart Dock. Detection and recovery are implemented in
`DockLatchProbe`.

The monitor checks screen geometry every five seconds and on screen-parameter
changes. Recovery runs only outside Mission Control, only for a gap over 10 pt,
and no more than once per second. It logs detection, recovery errors, and
clearance to Unified Logging (`AppLogger.dock`). The temporary file log
(`latch_probe.log`) and diagnostic scripts were removed after verification.

Mission Control exit also defers teardown of its event taps until after the
exit backoff. Those taps pass input through while quiescent. This reduces
contention during Dock's exit transition; it is a mitigation, not a proven
root-cause fix.

## Alternatives considered

- **Restart Dock:** did not reliably clear the stale reservation; can flash the
  screen and interrupt Dock state.
- **Toggle autohide through System Events:** selected. It mirrors the manual
  Option-Command-D reset without restarting Dock. Observed recovery latency was
  0.2–1.1 seconds in the recorded sample.
- **Leave the gap for manual repair:** rejected because users must toggle Dock
  autohide themselves.

## Consequences

- A latch can clear without a visible Dock restart.
- The underlying macOS condition can still recur; MCSC repairs the layout after
  detection.
- If System Events automation fails, MCSC logs the AppleScript error. Recovery
  is not guaranteed.
- The autohide pulse sets autohide back to `true`. Recovery only runs when
  autohide already reads as enabled.
- The 2026-11-19 observation recorded 22 cleared latches among 365 Mission
  Control exits. This is one machine and one observation period, not a general
  reliability guarantee.

## References

- `MCSC/Services/Dock/DockLatchProbe.swift`
- `MCSC/Services/MissionControl/MissionControlHoverService+Observers.swift`
- `docs/DIAGNOSTICS.md`
- `docs/rca/2026-11-19-dock-autohide-latch.md`
