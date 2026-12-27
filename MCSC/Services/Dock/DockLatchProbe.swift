import Cocoa
import os

/// Dedicated monitor and silent auto-recovery service for the ~113-118 pt
/// Dock autohide latch bug on macOS.
///
/// Observed behavior: with autohide enabled, exiting Mission Control sometimes
/// leaves a ~113-118 pt bottom reservation in `visibleFrame` while the Dock is
/// hidden. The exact Dock-to-WindowManager failure is not observable from MCSC.
///
/// This service provides:
/// 1. Passive detection and Unified Log reporting (`AppLogger.dock`).
/// 2. Layer 2 auto-recovery: outside Mission Control, pulses Dock autohide
///    off/on via System Events (`delay 0.25`) so Dock recomputes its inset
///    without killing Dock. Observed recovery latency: 0.2-1.1 s (median 0.5 s).
///
/// TODO(dock-latch): Reassess monitoring and recovery once macOS stops
/// reproducing the stale reservation.
@MainActor
enum DockLatchProbe {
    /// Gap (pt) above which the bottom reservation counts as a latch when autohide is ON.
    /// Healthy autohide reserves 0-1 pt hot-edge padding; the ghost bar reserves ~113-118 pt.
    private static let latchThreshold: CGFloat = 10.0

    /// Formation bracket delays after exit detection.
    private static let bracketDelays: [TimeInterval] = [0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 5.0]

    /// Periodic heartbeat check interval (seconds) while monitoring.
    private static let heartbeatInterval: TimeInterval = 5.0

    /// Re-check interval while latch persists (seconds).
    private static let ongoingLatchInterval: TimeInterval = 30.0

    // MARK: - Live Monitoring State

    private static var isMonitoring = false
    private static var screenObserver: NSObjectProtocol?
    private static var heartbeatTimer: Timer?
    private static var pendingSampleTimers: [Timer] = []
    private static var isCurrentlyLatched = false
    private static var latchStartTime: Double = 0
    private static var lastOngoingLogTime: Double = 0
    private static var latchIncidentCount = 0

    // Metadata tracking
    private static var lastExitSource: String = "none"
    private static var lastExitTime: Double = 0
    private static var lastEntryTime: Double = 0

    // MARK: - Mission Control State Provider

    /// Provider to query whether Mission Control is currently active.
    /// Auto-recovery only executes while Mission Control is closed.
    static var isMissionControlActiveProvider: () -> Bool = { false }

    // MARK: - Auto-Recovery (Layer 2)

    private static var isRecovering = false
    private static var isRecoveryDenied = false
    private static var lastRecoveryAttemptTime: Double = 0
    private static let recoveryCooldown: TimeInterval = 1.0
    private static let automationDeniedErrorCode = -1743

    /// Silently clears a latched Dock reservation by pulsing Dock autohide off/on via AppleEvent.
    /// Observed to restore `visibleFrame` without killing Dock.
    static func recoverIfLatched(source: String, precomputedMetrics: ScreenMetrics? = nil) {
        guard !isMissionControlActiveProvider(), !isRecoveryDenied else { return }

        let metrics = precomputedMetrics ?? inspectScreens()
        guard metrics.latched else { return }

        let now = CACurrentMediaTime()
        guard !isRecovering, now - lastRecoveryAttemptTime >= recoveryCooldown else { return }

        isRecovering = true
        lastRecoveryAttemptTime = now

        let gapStr = String(format: "%.1f", metrics.worstGap)
        AppLogger.dock.notice(
            "Dock latch recovery: autohide pulse triggered for \(gapStr, privacy: .public)pt gap (source: \(source, privacy: .public))"
        )

        DispatchQueue.global(qos: .userInitiated).async {
            let script = """
            tell application "System Events"
                tell dock preferences
                    if autohide is true then
                        try
                            set autohide to false
                            delay 0.25
                            set autohide to true
                        on error errMsg number errNum
                            try
                                set autohide to true
                            end try
                            error errMsg number errNum
                        end try
                    end if
                end tell
            end tell
            """
            var error: NSDictionary?
            let appleScript = NSAppleScript(source: script)
            appleScript?.executeAndReturnError(&error)

            DispatchQueue.main.async {
                isRecovering = false
                if let error {
                    let code = error[NSAppleScript.errorNumber] as? Int
                    let desc = error[NSAppleScript.errorMessage] as? String ?? "\(error)"
                    if code == automationDeniedErrorCode {
                        isRecoveryDenied = true
                        AppLogger.dock.error(
                            "Dock latch recovery disabled: Automation permission denied for System Events (\(desc, privacy: .public))."
                        )
                    } else {
                        AppLogger.dock.error("Dock latch recovery error: \(desc, privacy: .public)")
                    }
                } else {
                    AppLogger.dock.debug("Dock latch recovery: AppleScript completed, awaiting layout sync")
                }
            }
        }
    }

    /// Best-effort synchronous restore if the app terminates mid-pulse.
    private static func restoreAutohideIfMidPulse() {
        guard isRecovering else { return }
        let script = """
        tell application "System Events"
            tell dock preferences
                set autohide to true
            end tell
        end tell
        """
        var error: NSDictionary?
        NSAppleScript(source: script)?.executeAndReturnError(&error)
        isRecovering = false
    }

    /// Public read-only latch status for live state inspection.
    static var isLatched: Bool {
        isCurrentlyLatched
    }

    /// Current worst bottom reservation gap across all displays.
    static var currentWorstGap: CGFloat {
        inspectScreens().worstGap
    }

    // MARK: - Lifecycle

    /// Starts passive background monitoring for Dock latch occurrences.
    static func startMonitoring() {
        guard !isMonitoring else { return }
        isMonitoring = true

        AppLogger.dock.info("Dock latch monitor started.")

        // 1. Observe screen parameter changes (AppKit fires when visibleFrame changes)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            Task { @MainActor in
                checkNow(source: "screen-parameters-changed")
            }
        }

        // 2. Heartbeat timer for periodic verification
        heartbeatTimer = Timer.scheduledCommon(
            interval: heartbeatInterval,
            repeats: true,
            tolerance: 1.0
        ) { _ in
            Task { @MainActor in
                checkNow(source: "heartbeat")
            }
        }

        // Initial check on launch
        checkNow(source: "initial-check")
    }

    /// Stops background monitoring.
    static func stopMonitoring() {
        guard isMonitoring else { return }
        isMonitoring = false

        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
            self.screenObserver = nil
        }
        heartbeatTimer?.invalidate()
        heartbeatTimer = nil
        cancelPendingSampleTimers()
        restoreAutohideIfMidPulse()

        AppLogger.dock.info("Dock latch monitor stopped.")
    }

    private static func cancelPendingSampleTimers() {
        for timer in pendingSampleTimers {
            timer.invalidate()
        }
        pendingSampleTimers.removeAll()
    }

    // MARK: - Entry / Session / Exit Sampling

    static func armOnEntry() {
        cancelPendingSampleTimers()
        lastEntryTime = CACurrentMediaTime()
        _ = sampleNow(label: "mc-enter", referenceTime: lastEntryTime)
        let timer = Timer.scheduledCommon(interval: 5.0, repeats: false, tolerance: 0.2) { _ in
            Task { @MainActor in
                _ = sampleNow(label: "mc-session", referenceTime: lastEntryTime)
            }
        }
        pendingSampleTimers.append(timer)
    }

    static func recordDeactivated(source: String) {
        lastExitSource = source
        lastExitTime = CACurrentMediaTime()
        AppLogger.dock.debug("MC deactivated via \(source, privacy: .public)")
    }

    static func armOnExit() {
        cancelPendingSampleTimers()
        let exitTime = CACurrentMediaTime()
        lastExitTime = exitTime
        _ = sampleNow(label: "exit-instant", referenceTime: exitTime)

        for delay in bracketDelays {
            let timer = Timer.scheduledCommon(interval: delay, repeats: false, tolerance: 0.1) { _ in
                Task { @MainActor in
                    _ = sampleNow(label: "t+\(String(format: "%.2f", delay))s", referenceTime: exitTime)
                }
            }
            pendingSampleTimers.append(timer)
        }
    }

    // MARK: - State Inspection & Verification

    /// Checks the current screen geometry and evaluates latch status.
    struct ScreenMetrics {
        let latched: Bool
        let autohide: Bool
        let worstGap: CGFloat
        let compactGaps: String
    }

    /// Checks the current screen geometry and evaluates latch status.
    /// Handles latch enter, persist, and exit state transitions.
    @discardableResult
    static func checkNow(source: String, precomputedMetrics: ScreenMetrics? = nil) -> Bool {
        let metrics = precomputedMetrics ?? inspectScreens()
        let now = CACurrentMediaTime()

        if metrics.latched {
            if !isCurrentlyLatched {
                // Transition: Clear -> LATCHED
                isCurrentlyLatched = true
                latchStartTime = now
                lastOngoingLogTime = now
                latchIncidentCount += 1

                // swiftlint:disable:next line_length
                AppLogger.dock
                    .fault(
                        "DOCK LATCH DETECTED #\(latchIncidentCount, privacy: .public): \(metrics.worstGap, privacy: .public)pt gap (source: \(source, privacy: .public), lastExit: \(lastExitSource, privacy: .public))"
                    )
            } else if now - lastOngoingLogTime >= ongoingLatchInterval {
                // Ongoing latch reminder
                lastOngoingLogTime = now
                let elapsed = String(format: "%.1f", now - latchStartTime)
                let gapStr = String(format: "%.1f", metrics.worstGap)
                // swiftlint:disable:next line_length
                AppLogger.dock
                    .error(
                        "Dock latch still active #\(latchIncidentCount, privacy: .public): elapsed \(elapsed, privacy: .public)s, worst gap \(gapStr, privacy: .public)pt (source: \(source, privacy: .public))"
                    )
            }

            // Layer 2: Auto-recover if outside Mission Control
            if !isMissionControlActiveProvider() {
                recoverIfLatched(source: source, precomputedMetrics: metrics)
            }
        } else {
            // Do not report clearance while the recovery pulse is still in its
            // temporary autohide-off state. Clearance requires both restored
            // autohide and a normal sub-threshold geometry.
            // TODO(dock-latch): Remove this temporary verification after the
            // macOS Dock/WindowManager root cause is fixed.
            if isCurrentlyLatched, metrics.autohide, metrics.worstGap <= latchThreshold {
                // Transition: LATCHED -> Clear
                let duration = String(format: "%.1f", now - latchStartTime)
                isCurrentlyLatched = false
                latchStartTime = 0

                AppLogger.dock.notice(
                    "Dock latch cleared #\(latchIncidentCount, privacy: .public) after \(duration, privacy: .public)s (source: \(source, privacy: .public))"
                )
            }
        }

        return metrics.latched
    }

    /// Evaluates all connected screens.
    private static func inspectScreens() -> ScreenMetrics {
        let autohide = CFPreferencesCopyAppValue(
            "autohide" as CFString,
            "com.apple.dock" as CFString
        ) as? Bool ?? false

        var compact: [String] = []
        var worstGap: CGFloat = 0

        for (index, screen) in NSScreen.screens.enumerated() {
            let gap = screen.frame.minY.distance(to: screen.visibleFrame.minY)
            let sID = index == 0 ? 0 : screen.displayID
            compact.append("s\(sID):\(String(format: "%.1f", gap))")
            if gap > worstGap {
                worstGap = gap
            }
        }

        let latched = autohide && worstGap > latchThreshold
        return ScreenMetrics(
            latched: latched,
            autohide: autohide,
            worstGap: worstGap,
            compactGaps: compact.joined(separator: ",")
        )
    }

    @discardableResult
    static func sampleNow(label: String, referenceTime: Double) -> Bool {
        let metrics = inspectScreens()
        let dtMs = Int((CACurrentMediaTime() - referenceTime) * 1000)
        let gapStr = String(format: "%.1f", metrics.worstGap)
        let status = metrics.latched ? "LATCH SIGHTING" : "clear"
        // swiftlint:disable:next line_length
        let message = "DockLatchProbe[\(label)] dt=+\(dtMs)ms ah=\(metrics.autohide) gaps=[\(metrics.compactGaps)] worst=\(gapStr)pt -> \(status)"

        if metrics.latched {
            AppLogger.dock.error("Dock latch probe: \(message, privacy: .public)")
            checkNow(source: label, precomputedMetrics: metrics)
        } else {
            AppLogger.dock.debug("Dock latch probe: \(message, privacy: .public)")
            if isCurrentlyLatched {
                checkNow(source: label, precomputedMetrics: metrics)
            }
        }
        return metrics.latched
    }
}

private extension NSScreen {
    /// Compact stable display identifier for probe lines (CGDirectDisplayID).
    var displayID: Int {
        (deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int) ?? -1
    }
}
