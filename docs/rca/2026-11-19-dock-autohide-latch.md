# RCA: Dock autohide latch after Mission Control

- Date: 2026-11-19
- Status: Mitigated; macOS root cause unconfirmed

## Summary

With Dock autohide enabled, Mission Control sometimes left a blank bottom
reservation of about 113–118 pt. Dock was hidden, but `NSScreen.visibleFrame`
still excluded that space. The user cleared it by toggling autohide off and on
with Option-Command-D.

MCSC now detects the oversized reservation and pulses Dock autohide off then
on through System Events. It does not restart Dock. The macOS defect can recur;
this is an automatic recovery, not a root-cause fix.

## Impact

Windows could not fill the reserved area. The gap remained until autohide was
toggled. On the observed machine, the latch appeared during Mission Control
use, most often around exits. The available evidence does not establish that
MCSC caused it.

## What happened

1. Mission Control opened and Dock displayed its Mission Control state.
2. On some exits, Dock hid while screen geometry retained a large bottom
   reservation.
3. MCSC observed the Mission Control exit and measured the screen gap.
4. The user toggled autohide off and on, which cleared the reservation.
5. MCSC recovery was changed to perform that preference pulse automatically.

## Evidence

The probe records Mission Control entry, exit, and subsequent screen gaps.
Unified Logs record recovery attempts and whether the gap cleared.

For the 2026-11-19 observation beginning around 04:00, logs recorded:

- 365 Mission Control exits.
- 22 latch detections, about 6% of exits.
- 22 detected gaps returning to 0 pt within 0.2–1.1 seconds after the pulse.
  Median observed recovery time was about 0.5 seconds.
- At 16:39, measured gap was 0 pt with autohide enabled.

These are measurements from one machine and one observation window. Repeated
samples of the same latched state are not separate incidents.

## Cause

The visible state points to a Dock/WindowManager layout mismatch: Dock hides,
but the screen's visible frame retains the Dock-sized reservation. The manual
autohide toggle clears it, which supports that diagnosis.

The exact internal failure is unknown. Available logs do not prove that a
specific Dock XPC call was dropped. MCSC's Mission Control event taps and their
exit-time lifecycle may increase timing pressure, but correlation does not
prove they caused the mismatch.

## Recovery and follow-up

The deployed mitigation checks for a gap over 10 pt while autohide is enabled,
then pulses autohide off and on outside Mission Control. A five-second
heartbeat and screen-parameter notifications drive monitoring. Recovery errors
and latch clearance are logged.

Earlier Dock-restart recovery was unreliable and could disrupt the desktop, so
the preference pulse was selected instead. Monitor Unified Logging
(`AppLogger.dock`); count a new incident only when gap transitions from clear
to latched. The temporary `latch_probe.log` file and capture scripts were
removed after the Dec 2–25 verification window.

## References

- `docs/adr/0002-dock-autohide-latch-recovery.md`
- `MCSC/Services/Dock/DockLatchProbe.swift`
- `MCSC/Services/MissionControl/MissionControlHoverService+Observers.swift`
