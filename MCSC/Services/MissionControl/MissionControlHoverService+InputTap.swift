import ApplicationServices
import Cocoa

/// Global `mouseMoved` / `leftMouseDown` / `flagsChanged` event tap for
/// `MissionControlHoverService`. Installed only while the hover-close feature
/// is enabled; the callback drives overlay show/hide and action execution.
/// Split from the main file to stay under the SwiftLint `file_length` budget.
@MainActor
extension MissionControlHoverService {
    func startInputTap() {
        guard eventTap == nil else {
            // Re-enabling the hover feature mid-session reuses the tap; it must
            // not inherit modifier state from before the feature was disabled.
            resyncModifierFlags()
            return
        }

        // NOTE: CGEventType.scrollWheel is explicitly EXCLUDED from this mask.
        // On macOS, all two-finger trackpad gestures (swipes, pinches, double taps) emit
        // scrollWheel events with horizontal/vertical deltas. Intercepting scrollWheel here
        // would falsely trigger space transition suppression and break two-finger gesture routing.
        let mask = (1 << CGEventType.mouseMoved.rawValue)
            | (1 << CGEventType.leftMouseDown.rawValue)
            | (1 << CGEventType.leftMouseDragged.rawValue)
            | (1 << CGEventType.leftMouseUp.rawValue)
            | (1 << CGEventType.flagsChanged.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: { _, type, event, refcon -> Unmanaged<CGEvent>? in
                guard let refcon else { return Unmanaged.passUnretained(event) }
                let service = Unmanaged<MissionControlHoverService>.fromOpaque(refcon).takeUnretainedValue()

                if let processed = service.handleTapEvent(type: type, event: event) {
                    return Unmanaged.passUnretained(processed)
                }
                return nil
            },
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            return
        }

        self.eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        // Install-then-resync closes the gap between the entry resync and the
        // tap going live: a modifier released in that window would otherwise
        // be dropped and pin the overlay for the whole session.
        resyncModifierFlags()
        AppLogger.missionControl.info("MissionControl mouse input tap dynamically enabled for MC session.")
    }

    /// Dispatches events received on the input tap. Returns the event to pass through, or nil to swallow.
    private func handleTapEvent(type: CGEventType, event: CGEvent) -> CGEvent? {
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap = eventTap {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
            let reason = type == .tapDisabledByTimeout ? "timeout" : "user input"
            AppLogger.missionControl
                .warning("MissionControl input tap disabled by system (\(reason, privacy: .public)); re-enabled.")
            // Modifier events during the disabled window were never delivered,
            // so the cached flags can be stale. Re-read the hardware state.
            let resync = { [weak self] in
                self?.resyncModifierFlags()
            }
            if Thread.isMainThread {
                resync()
            } else {
                DispatchQueue.main.async { resync() }
            }
            return event
        }

        // Exit quiescence (Dock latch guard): after Mission Control closes the
        // tap stays installed only so its teardown can be deferred past the
        // Dock's autohide-restore XPC window. While inactive, pass every event
        // straight through — no main-thread hops, no state mutation — so the
        // exit sequence sees zero MCSC-induced contention.
        guard isMissionControlActive, isTracking, isEnabled else { return event }

        if type == .flagsChanged {
            handleFlagsChangedTap(event: event)
            return event
        }

        if type == .leftMouseDown {
            let location = event.location
            // The click carries the authoritative modifier flags. Reconcile
            // before executing so a missed flagsChanged can never run the
            // wrong action (minimize/quit/fullscreen instead of close).
            let clickFlags = event.flags
            var intercepted = false
            let testClick = { [weak self] in
                self?.applyModifierFlags(clickFlags, source: "click")
                intercepted = self?.handleMouseDown(at: location) ?? false
            }
            if Thread.isMainThread {
                testClick()
            } else {
                DispatchQueue.main.sync { testClick() }
            }

            if intercepted {
                return nil // Swallow the click so Mission Control does not dismiss prematurely
            }

            let dismissActions = { [weak self] in
                self?.hideAllOverlays()
            }
            if Thread.isMainThread {
                dismissActions()
            } else {
                DispatchQueue.main.async { dismissActions() }
            }
            return event
        }

        if type == .leftMouseDragged {
            let location = event.location
            let notifyDrag = { [weak self] in
                self?.handleMouseDragged(at: location)
            }
            if Thread.isMainThread {
                notifyDrag()
            } else {
                DispatchQueue.main.async { notifyDrag() }
            }
            return event
        }

        if type == .leftMouseUp {
            let location = event.location
            let notifyUp = { [weak self] in
                self?.handleMouseUp(at: location)
            }
            if Thread.isMainThread {
                notifyUp()
            } else {
                DispatchQueue.main.async { notifyUp() }
            }
            return event
        }

        let location = event.location
        if Thread.isMainThread {
            handleMouseMoved(at: location)
        } else {
            DispatchQueue.main.async { [weak self] in
                self?.handleMouseMoved(at: location)
            }
        }
        return event
    }

    private func handleFlagsChangedTap(event: CGEvent) {
        let cmdPressed = event.flags.contains(.maskCommand)
        let optionPressed = event.flags.contains(.maskAlternate)
        let controlPressed = event.flags.contains(.maskControl)
        let notifyFlags = { [weak self] in
            self?.handleFlagsChanged(
                cmdPressed: cmdPressed,
                optionPressed: optionPressed,
                controlPressed: controlPressed
            )
        }
        if Thread.isMainThread {
            notifyFlags()
        } else {
            DispatchQueue.main.async { notifyFlags() }
        }
    }

    func stopInputTap() {
        if let source = runLoopSource {
            CFRunLoopSourceInvalidate(source)
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            eventTap = nil
            AppLogger.missionControl.info("MissionControl mouse input tap dynamically stopped (MC closed).")
        }
    }
}
