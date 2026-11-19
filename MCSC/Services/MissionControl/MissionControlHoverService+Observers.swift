import ApplicationServices
import Cocoa

extension MissionControlHoverService {
    static let dockNotifications = [
        "AXExposeShowAllWindows",
        "AXExposeShowFrontWindows",
        "AXExposeExit",
        "AXExposeShowDesktop"
    ]

    func setupDockProcessObservers() {
        guard dockLaunchObserver == nil, dockTerminateObserver == nil else { return }

        dockLaunchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didLaunchApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == "com.apple.dock" else { return }
                AppLogger.dock.info("Dock launched (PID: \(app.processIdentifier)). Reconnecting AXObserver.")
                self?.setupDockObserver()
            }
        }

        dockTerminateObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didTerminateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                guard let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == "com.apple.dock" else { return }
                AppLogger.dock.notice("Dock terminated (PID: \(app.processIdentifier)). Stopping AXObserver.")
                self?.stopDockObserver()
                if self?.isMissionControlActive == true {
                    self?.handleDeactivated(source: "dock-terminated")
                }
            }
        }
    }

    func removeDockProcessObservers() {
        if let observer = dockLaunchObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            dockLaunchObserver = nil
        }
        if let observer = dockTerminateObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
            dockTerminateObserver = nil
        }
    }

    func setupDockObserver() {
        stopDockObserver()

        guard let dockApp = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.dock").first,
              !dockApp.isTerminated
        else {
            AppLogger.dock.error("Dock process not found or terminated for AXObserver")
            return
        }

        let pid = dockApp.processIdentifier
        var observer: AXObserver?
        let result = AXObserverCreate(pid, { _, _, notification, refcon in
            guard let refcon else { return }
            let service = Unmanaged<MissionControlHoverService>.fromOpaque(refcon).takeUnretainedValue()
            let notif = notification as String
            MainActor.assumeIsolated {
                service.handleDockNotification(notif)
            }
        }, &observer)

        guard result == .success, let obs = observer else {
            AppLogger.dock.error("Failed to create AXObserver for Dock: \(result.rawValue)")
            if isTracking {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                    guard let self, self.isTracking, self.axObserver == nil else { return }
                    self.setupDockObserver()
                }
            }
            return
        }

        let dockElement = AXUIElementCreateApplication(pid)
        self.dockAXElement = dockElement

        let refcon = UnsafeMutableRawPointer(Unmanaged.passUnretained(self).toOpaque())
        for notif in Self.dockNotifications {
            let addResult = AXObserverAddNotification(obs, dockElement, notif as CFString, refcon)
            if addResult != .success {
                AppLogger.dock.warning("Failed to add observer for \(notif): \(addResult.rawValue)")
            }
        }

        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
        self.axObserver = obs
    }

    func stopDockObserver() {
        if let obs = axObserver {
            if let dockElement = dockAXElement {
                for notif in Self.dockNotifications {
                    AXObserverRemoveNotification(obs, dockElement, notif as CFString)
                }
            }
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(obs), .commonModes)
            self.axObserver = nil
            self.dockAXElement = nil
        }
    }

    func handleActivated() {
        // A fresh MC session wins over any pending exit teardown: the taps are
        // about to be reused, so cancel the deferred stop instead.
        deferredTeardownTimer?.invalidate()
        if deferredTeardownTimer != nil {
            DockLatchProbe.emit("pending teardown cancelled (MC re-entered)")
        }
        deferredTeardownTimer = nil
        // TEMP-DEBUG-LATCH: entry-time + mid-session gap samples tell apart a
        // pre-existing latch and a latch formed mid-session from one formed
        // during the exit race.
        DockLatchProbe.armOnEntry()
        guard !isMissionControlActive else { return }
        isMissionControlActive = true
        lastKnownSpaceID = spaceService.currentSpaceID()

        guard isEnabled else { return }

        startInputTap()
        fetchWindows()
        startWindowFetchTimer()
        startKeyboardSession()

        if let mouseLocation = CGEvent(source: nil)?.location {
            updateOverlay(at: mouseLocation)
        }
    }

    /// Protocol entry point. `source` overloads carry the exit trigger for the
    /// latch probe (TEMP-DEBUG-LATCH): `dock-ax-*`, `key-*`,
    /// `mousemove-mc-gone`, `dock-terminated`, `unspecified`.
    func handleDeactivated() {
        handleDeactivated(source: "unspecified")
    }

    func handleDeactivated(source: String) {
        DockLatchProbe.recordDeactivated(source: source)
        isMissionControlActive = false
        isDragging = false
        isMouseDown = false
        isSpaceTransitioning = false
        spaceTransitionTimeoutTimer?.invalidate()
        spaceTransitionTimeoutTimer = nil
        lastKnownSpaceID = nil
        stopWindowFetchTimer()
        hideAllOverlays()
        windows = []
        currentMatches = []
        searchSession = WindowSearchSession()
        scheduleDeferredTeardown()
    }

    /// Arms the one-shot teardown of the MC-scoped event taps for the end of
    /// the exit-backoff window (`HoverServiceTiming.exitTeardown`).
    ///
    /// ## Dock latch guard (113 pt stale reservation)
    /// While Mission Control exits, Dock flips autohide back on and pushes its
    /// layout reservation to WindowManager. CGEventTap create/destroy and HID
    /// tap re-enable churn at that exact instant perturbs event ordering and
    /// reproduces the latch where the Dock bar is hidden but ~113 pt stays
    /// reserved. Tearing the taps down here instead — while they already pass
    /// everything through untouched (see `handleTapEvent`'s quiescent guard) —
    /// keeps Dock's exit sequence free of MCSC-induced contention.
    ///
    /// Idempotent: armed only when no timer is pending; `handleActivated`
    /// cancels a pending teardown so an immediate re-entry reuses the taps.
    ///
    /// TODO(dock-latch): Revisit this delay after the Dock/WindowManager root cause is known.
    /// Remove it if exit-time tap teardown no longer needs quiescence.
    func scheduleDeferredTeardown() {
        guard deferredTeardownTimer == nil else { return }
        // TEMP-DEBUG-LATCH: arm here (not in markActive) so every exit path —
        // AXExposeExit, mouse-move detection, keyboard exit keys, space
        // switch — is sampled, not just the Dock-notification path.
        DockLatchProbe.armOnExit()
        DockLatchProbe.emit(
            "teardown deferred \(HoverServiceTiming.exitTeardown)s (taps: mouse=\(eventTap != nil) key=\(keyboardTap != nil))"
        )
        deferredTeardownTimer = Timer.scheduledCommon(
            interval: HoverServiceTiming.exitTeardown,
            repeats: false,
            tolerance: HoverServiceTiming.exitTeardownTolerance
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isMissionControlActive else { return }
                self.deferredTeardownTimer = nil
                self.stopInputTap()
                self.stopKeyboardSession()
                DockLatchProbe.emit("deferred teardown executed (taps gone)")
                AppLogger.dock.info(
                    "Dock latch guard: exit quiescence over, MC event taps torn down after backoff."
                )
            }
        }
        AppLogger.dock.info(
            "Dock latch guard: MC exit, tap teardown deferred \(HoverServiceTiming.exitTeardown, privacy: .public)s to keep Dock/WindowManager quiescent."
        )
    }

    func handleDockNotification(_ notification: String) {
        switch notification {
        case "AXExposeExit", "AXExposeShowDesktop":
            missionControlService?.markActive(false)
            handleDeactivated(source: "dock-ax-\(notification)")
        case "AXExposeShowAllWindows", "AXExposeShowFrontWindows":
            missionControlService?.markActive(true)
            handleActivated()
        default:
            break
        }
    }
}
