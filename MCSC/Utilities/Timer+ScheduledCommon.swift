import Foundation

/// Centralizes the `RunLoop.main` in `.common` modes + tolerance pattern used
/// for Mission Control's window-list poll (0.5 s during Exposé) and the
/// keyboard-search idle clear (2 s). Using `.common` modes ensures the timers
/// fire while Mission Control's tracking run loop is active, and tolerance
/// allows the system to coalesce the timer for power efficiency.
///
/// Shared by `MissionControlHoverService` and its extensions; kept internal so
/// both files schedule timers identically.
enum HoverServiceTiming {
    static let windowPoll: TimeInterval = 0.5
    static let windowPollTolerance: TimeInterval = 0.05
    static let queryIdle: TimeInterval = 2.0
    static let queryIdleTolerance: TimeInterval = 0.2
    /// Lifetime of the exit-quiescence window: MC-scoped event taps stay
    /// installed (pass-through only) this long after Mission Control closes,
    /// matching `MissionControlService`'s 1.2 s `exitBackoffUntil`, and are
    /// torn down only once the Dock/WindowManager layout settles. Teardown at
    /// the exit instant itself perturbs event ordering while Dock restores
    /// autohide and can latch the ~113 pt stale reservation.
    static let exitTeardown: TimeInterval = 1.2
    static let exitTeardownTolerance: TimeInterval = 0.1
}

extension Timer {
    /// Creates and schedules a timer on `RunLoop.main` in `.common` modes with
    /// the given tolerance. The timer is auto-added to the run loop and
    /// returned for invalidation by the caller.
    static func scheduledCommon(
        interval: TimeInterval,
        repeats: Bool,
        tolerance: TimeInterval,
        block: @escaping (Timer) -> Void
    ) -> Timer {
        let timer = Timer(timeInterval: interval, repeats: repeats, block: block)
        timer.tolerance = tolerance
        RunLoop.main.add(timer, forMode: .common)
        return timer
    }
}
