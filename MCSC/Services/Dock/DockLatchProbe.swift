import Cocoa
import os

/// Dedicated diagnostic monitor, logger, and silent auto-recovery service for the
/// ~113-118 pt Dock autohide latch bug on macOS.
///
/// ## Operational Principle: Layer 2 Silent Auto-Recovery
/// On macOS with autohide enabled, if an app dies or Dock modifies tiles while inside
/// Mission Control (`autoHideOn = 0`), Dock pushes a ~118 pt reservation to `WindowManager`.
/// On Mission Control exit, Dock never invokes `setDockInfo` to restore a 0 pt reservation.
///
/// Traditional healers failed because they used `killall Dock`, causing black screen flashes,
/// destroyed Mission Control state, and potential re-latching.
///
/// This service provides:
/// 1. Passive detection and forensic timeline logging.
/// 2. Instant, flicker-free Layer 2 auto-recovery: when a latch is detected outside
///    Mission Control, it silently pulses Dock's autohide setting via AppleEvent (~30 ms).
///    Dock immediately recalculates its inset as 0.0 pt and commits `setDockInfo(0.0)`
///    to `WindowManager` with zero screen flicker and no Dock restart.
///
/// TODO(dock-latch): Once macOS root cause is fixed and monitoring confirms the latch no longer
/// recurs, remove forensic sampling/heartbeat and diagnostic scripts. Reassess whether recovery
/// should remain as a safety net.
@MainActor
enum DockLatchProbe {
    /// Gap (pt) above which the bottom reservation counts as a latch when autohide is ON.
    /// Healthy autohide reserves 0-1 pt hot-edge padding; the ghost bar reserves ~113-118 pt.
    private static let latchThreshold: CGFloat = 10.0

    /// Formation bracket delays after exit detection (dense bracketing).
    private static let bracketDelays: [TimeInterval] = [0.25, 0.5, 1.0, 1.5, 2.0, 3.0, 5.0]

    /// Periodic heartbeat check interval (seconds) while monitoring.
    private static let heartbeatInterval: TimeInterval = 5.0

    /// Re-check interval while latch persists (seconds).
    private static let ongoingLatchInterval: TimeInterval = 30.0

    /// Dedicated log file for probe events.
    private static let probeFileURL: URL = {
        let dir = FileManager.default
            .urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let logDir = dir.appendingPathComponent("Logs/MCSC", isDirectory: true)
        try? FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
        return logDir.appendingPathComponent("latch_probe.log")
    }()

    private static let emitFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return formatter
    }()

    // MARK: - Live Monitoring State

    private static var isMonitoring = false
    private static var screenObserver: NSObjectProtocol?
    private static var heartbeatTimer: Timer?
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
    private static var lastRecoveryAttemptTime: Double = 0
    private static let recoveryCooldown: TimeInterval = 1.0

    /// Silently clears a latched Dock reservation by pulsing Dock autohide off/on via AppleEvent.
    ///
    /// ## Why This Works (Layer 2)
    /// When macOS Dock handles an application death or tile removal while in Mission Control,
    /// its internal flag `autoHideOn` is 0, causing it to push a ~118 pt reservation to `WindowManager`.
    /// On Mission Control exit, Dock never invokes `setDockInfo` to restore 0 pt reservation.
    ///
    /// Toggling autohide via System Events tells Dock directly via Mach AppleEvents to refresh its
    /// autohide posture. Dock calculates `inset = 0.0pt`, sends `setDockInfo(0.0)` to `WindowManager`,
    /// and `WindowManager` immediately restores full visibleFrame (0 pt gap) in ~30 ms without killing
    /// Dock or causing any screen flash.
    static func recoverIfLatched(source: String) {
        guard !isMissionControlActiveProvider() else { return }

        let metrics = inspectScreens()
        guard metrics.latched else { return }

        let now = CACurrentMediaTime()
        guard !isRecovering, now - lastRecoveryAttemptTime >= recoveryCooldown else { return }

        isRecovering = true
        lastRecoveryAttemptTime = now

        let gapStr = String(format: "%.1f", metrics.worstGap)
        emit("⚡ [DOCK LATCH RECOVERY] Attempting silent autohide sync (gap: \(gapStr)pt, source: \(source))")
        AppLogger.dock.notice("⚡ Dock latch recovery: silent autohide sync triggered for \(gapStr, privacy: .public)pt gap")

        DispatchQueue.global(qos: .userInitiated).async {
            let script = """
            tell application "System Events"
                tell dock preferences
                    set autohide to false
                    delay 0.25
                    set autohide to true
                end tell
            end tell
            """
            var error: NSDictionary?
            let appleScript = NSAppleScript(source: script)
            appleScript?.executeAndReturnError(&error)

            DispatchQueue.main.async {
                isRecovering = false
                if let error {
                    let desc = error[NSAppleScript.errorMessage] as? String ?? "\(error)"
                    emit("❌ [DOCK LATCH RECOVERY FAILED] AppleScript error: \(desc)")
                    AppLogger.dock.error("Dock latch recovery error: \(desc, privacy: .public)")
                } else {
                    emit("⚡ [DOCK LATCH RECOVERY] AppleScript completed, awaiting layout sync")
                }
            }
        }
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

        emit("=== DockLatchProbe: passive monitoring started (notification + \(heartbeatInterval)s heartbeat) ===")
        AppLogger.dock.info("Dock latch monitor started.")

        // 1. Observe screen parameter changes (AppKit fires when visibleFrame changes)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { _ in
            _ = MainActor.assumeIsolated {
                checkNow(source: "screen-parameters-changed")
            }
        }

        // 2. Heartbeat timer for periodic verification
        heartbeatTimer = Timer.scheduledCommon(
            interval: heartbeatInterval,
            repeats: true,
            tolerance: 1.0
        ) { _ in
            _ = MainActor.assumeIsolated {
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

        emit("=== DockLatchProbe: passive monitoring stopped ===")
        AppLogger.dock.info("Dock latch monitor stopped.")
    }

    // MARK: - Log Emitter

    static func emit(_ message: String) {
        let line = "\(emitFormatter.string(from: Date())) \(message)\n"
        if let data = line.data(using: .utf8) {
            if FileManager.default.fileExists(atPath: probeFileURL.path),
               let handle = try? FileHandle(forWritingTo: probeFileURL) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: data)
            } else {
                try? data.write(to: probeFileURL, options: .atomic)
            }
        }
    }

    // MARK: - Entry / Session / Exit Sampling

    static func armOnEntry() {
        lastEntryTime = CACurrentMediaTime()
        _ = sampleNow(label: "mc-enter", referenceTime: lastEntryTime)
        _ = Timer.scheduledCommon(interval: 5.0, repeats: false, tolerance: 0.2) { _ in
            MainActor.assumeIsolated {
                _ = sampleNow(label: "mc-session", referenceTime: lastEntryTime)
            }
        }
    }

    static func recordDeactivated(source: String) {
        lastExitSource = source
        lastExitTime = CACurrentMediaTime()
        emit("MC deactivated via \(source)")
    }

    static func armOnExit() {
        let exitTime = CACurrentMediaTime()
        lastExitTime = exitTime
        emit("MC exit detected — bracketing formation (source: \(lastExitSource))")
        _ = sampleNow(label: "exit-instant", referenceTime: exitTime)

        for delay in bracketDelays {
            _ = Timer.scheduledCommon(interval: delay, repeats: false, tolerance: 0.1) { _ in
                MainActor.assumeIsolated {
                    _ = sampleNow(label: "t+\(String(format: "%.2f", delay))s", referenceTime: exitTime)
                }
            }
        }
    }

    // MARK: - State Inspection & Verification

    /// Checks the current screen geometry and evaluates latch status.
    private struct ScreenMetrics {
        let latched: Bool
        let autohide: Bool
        let worstGap: CGFloat
        let details: [String]
    }

    /// Checks the current screen geometry and evaluates latch status.
    /// Handles latch enter, persist, and exit state transitions.
    @discardableResult
    static func checkNow(source: String) -> Bool {
        let metrics = inspectScreens()
        let now = CACurrentMediaTime()

        if metrics.latched {
            if !isCurrentlyLatched {
                // Transition: Clear -> LATCHED
                isCurrentlyLatched = true
                latchStartTime = now
                lastOngoingLogTime = now
                latchIncidentCount += 1

                let dockPID = NSRunningApplication.runningApplications(
                    withBundleIdentifier: "com.apple.dock"
                ).first?.processIdentifier ?? -1
                let frontApp = NSWorkspace.shared.frontmostApplication?.localizedName ?? "unknown"
                let frontPID = NSWorkspace.shared.frontmostApplication?.processIdentifier ?? -1
                let timeSinceExit = lastExitTime > 0 ? String(format: "%.2fs ago", now - lastExitTime) : "n/a"

                let banner = """
                🚨 [DOCK LATCH DETECTED #\(latchIncidentCount)] (source: \(source))
                   Worst gap: \(String(format: "%.1f", metrics.worstGap))pt (autohide=\(metrics.autohide))
                   Screens: [\(metrics.details.joined(separator: " | "))]
                   Dock PID: \(dockPID)
                   Frontmost app: \(frontApp) (PID: \(frontPID))
                   Last MC exit: \(lastExitSource) (\(timeSinceExit))
                """
                emit(banner)
                // swiftlint:disable:next line_length
                AppLogger.dock.fault("🚨 DOCK LATCH DETECTED #\(latchIncidentCount, privacy: .public): \(metrics.worstGap, privacy: .public)pt gap (source: \(source, privacy: .public))")
            } else if now - lastOngoingLogTime >= ongoingLatchInterval {
                // Ongoing latch reminder
                lastOngoingLogTime = now
                let elapsed = String(format: "%.1f", now - latchStartTime)
                let gapStr = String(format: "%.1f", metrics.worstGap)
                let reminder = "⏳ [DOCK LATCH STILL ACTIVE #\(latchIncidentCount)] " +
                               "elapsed: \(elapsed)s, worst gap: \(gapStr)pt (source: \(source))"
                emit(reminder)
                AppLogger.dock.error("Dock latch still active: \(reminder, privacy: .public)")
            }

            // Layer 2: Auto-recover if outside Mission Control
            if !isMissionControlActiveProvider() {
                recoverIfLatched(source: source)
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
                let gapStr = String(format: "%.1f", metrics.worstGap)
                isCurrentlyLatched = false
                latchStartTime = 0

                let clearMsg = "✅ [DOCK LATCH CLEARED #\(latchIncidentCount)] " +
                               "Latch resolved after \(duration)s (source: \(source), worst gap: \(gapStr)pt)"
                emit(clearMsg)
                AppLogger.dock.notice("Dock latch cleared after \(duration, privacy: .public) seconds.")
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

        var details: [String] = []
        var worstGap: CGFloat = 0

        for (index, screen) in NSScreen.screens.enumerated() {
            let gap = screen.frame.minY.distance(to: screen.visibleFrame.minY)
            let sID = index == 0 ? 0 : screen.displayID
            let fStr = NSStringFromRect(screen.frame)
            let vfStr = NSStringFromRect(screen.visibleFrame)
            details.append("s\(sID): gap=\(String(format: "%.1f", gap))pt (frame=\(fStr), visible=\(vfStr))")
            if gap > worstGap {
                worstGap = gap
            }
        }

        let latched = autohide && worstGap > latchThreshold
        return ScreenMetrics(latched: latched, autohide: autohide, worstGap: worstGap, details: details)
    }

    @discardableResult
    static func sampleNow(label: String, referenceTime: Double) -> Bool {
        let metrics = inspectScreens()
        var gapsSummary: [String] = []
        for (index, screen) in NSScreen.screens.enumerated() {
            let gap = screen.frame.minY.distance(to: screen.visibleFrame.minY)
            gapsSummary.append("s\(index == 0 ? 0 : screen.displayID):\(String(format: "%.1f", gap))")
        }

        let dtMs = Int((CACurrentMediaTime() - referenceTime) * 1000)
        let gapStr = String(format: "%.1f", metrics.worstGap)
        let status = metrics.latched ? "LATCH SIGHTING" : "clear"
        let gapsStr = gapsSummary.joined(separator: ",")
        let message = "DockLatchProbe[\(label)] dt=+\(dtMs)ms ah=\(metrics.autohide) gaps=[\(gapsStr)] worst=\(gapStr)pt -> \(status)"
        emit(message)

        if metrics.latched {
            AppLogger.dock.error("Dock latch probe: \(message, privacy: .public)")
            // Also trigger transition handling if not already flagged
            checkNow(source: label)
            if !isMissionControlActiveProvider() {
                recoverIfLatched(source: label)
            }
        } else {
            AppLogger.dock.debug("Dock latch probe: \(message, privacy: .public)")
            if isCurrentlyLatched {
                checkNow(source: label)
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
