import ApplicationServices
import Cocoa
import os

/// The application delegate for the MCSC menu bar utility.
///
/// Responsibilities:
/// - Configures the app as an accessory (menu bar only, no Dock icon).
/// - Builds the menu bar status item and its toggle menu exactly once.
/// - Assembles the `ShortcutViewModel` with its service dependencies.
/// - Requests Accessibility permission (with a polling fallback) and boots
///   the ViewModel once trust is granted.
/// - Observes system sleep/wake so the event tap can be stopped and
///   restarted cleanly around sleep cycles.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var viewModel: ShortcutViewModel?
    private var statusItem: NSStatusItem?
    private var sleepObserver: NSObjectProtocol?
    private var wakeObserver: NSObjectProtocol?
    private var settingsController: SettingsWindowController?

    /// Repeating poll used while Accessibility permission has not yet been
    /// granted. Invalidated the moment trust is detected or the app quits.
    private var accessibilityPollTimer: Timer?

    func applicationDidFinishLaunching(_: Notification) {
        // Hide dock icon (menu bar utility, no Dock presence).
        NSApp.setActivationPolicy(.accessory)

        // Boot headless background diagnostics
        DiagnosticService.shared.start()

        let eventTap = EventTapService()
        let accessibility = AccessibilityService()
        let missionControl = MissionControlService()
        let launchAtLogin = LaunchAtLoginService()

        viewModel = ShortcutViewModel(eventTapService: eventTap,
                                      accessibilityService: accessibility,
                                      missionControlService: missionControl,
                                      launchAtLoginService: launchAtLogin)

        // Start after ShortcutViewModel installs isMissionControlActiveProvider
        // so the initial check cannot fire while Mission Control is open.
        DockLatchProbe.startMonitoring()

        DiagnosticService.shared.liveStateProvider = { [weak self] in
            guard let self, let vm = self.viewModel else { return [:] }
            var state: [String: Any] = [
                "isMissionControlActive": vm.missionControlService.isMissionControlActive,
                "isKeyboardNavigationEnabled": vm.config.isKeyboardNavigationEnabled,
                "isAutoEjectEnabled": vm.config.isAutoEjectEnabled,
                "isHoverTracking": vm.hoverService.isTracking,
                "isHoverEnabled": vm.hoverService.isEnabled,
                "isDragging": vm.hoverService.isDragging,
                "trackedWindowsCount": vm.hoverService.trackedWindowsCount,
                "isDockLatched": DockLatchProbe.isLatched,
                "worstDockGap": DockLatchProbe.currentWorstGap
            ]
            if let hovered = vm.hoverService.currentHoveredWindow {
                state["hoveredWindowOwner"] = hovered[kCGWindowOwnerName as String] as? String ?? ""
                state["hoveredWindowID"] = hovered[kCGWindowNumber as String] as? CGWindowID ?? 0
            }
            if let frame = vm.hoverService.currentHoveredWindowFrame {
                state["currentPreviewFrame"] = [
                    "x": frame.origin.x,
                    "y": frame.origin.y,
                    "w": frame.width,
                    "h": frame.height
                ]
            }
            return state
        }

        // Build the status bar menu after the ViewModel exists so every toggle
        // reflects real configuration. This runs exactly once — calling
        // `statusItem(withLength:)` again would leak a second menu bar icon.
        setupStatusBar()

        // Request Accessibility permission (prompts via System Settings when
        // needed). The ViewModel only starts listening once trusted.
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true]
        let isTrusted = AXIsProcessTrustedWithOptions(options as CFDictionary)
        updateStatusBar(isTrusted: isTrusted)

        if isTrusted {
            viewModel?.start()
        } else {
            AppLogger.app.info("Waiting for accessibility permissions...")
            // Poll for trust so the app boots the moment the user grants
            // permission in System Settings, without requiring a relaunch.
            accessibilityPollTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] timer in
                MainActor.assumeIsolated {
                    if AXIsProcessTrusted() {
                        self?.updateStatusBar(isTrusted: true)
                        self?.viewModel?.start()
                        self?.accessibilityPollTimer = nil
                        timer.invalidate()
                    }
                }
            }
        }

        // Observe sleep/wake to recreate event tap
        sleepObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.willSleepNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                AppLogger.app.info("System sleeping - stopping event tap")
                self?.viewModel?.stop()
            }
        }

        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                AppLogger.app.info("System woke up - restarting event tap")
                self?.viewModel?.start()
            }
        }
    }

    /// Creates the minimal menu bar status item.
    /// All feature toggles now live in Settings (General/Shortcuts/Gestures);
    /// the menu only exposes Settings and Quit to stay minimal (AGENTS.md: lightweight).
    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        updateStatusBar(isTrusted: AXIsProcessTrusted())
    }

    private func updateStatusBar(isTrusted: Bool) {
        if let button = statusItem?.button {
            let symbolName = isTrusted ? "command.circle" : "command.circle.fill"
            button.image = NSImage(systemSymbolName: symbolName, accessibilityDescription: "MCSC")
            button.toolTip = isTrusted ? "MCSC" : "MCSC (Accessibility Permission Required)"
        }

        let menu = NSMenu()

        if !isTrusted {
            let warningItem = NSMenuItem(
                title: "⚠️ Accessibility Permission Required",
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            warningItem.target = self
            menu.addItem(warningItem)

            let grantItem = NSMenuItem(
                title: "Open System Settings…",
                action: #selector(openAccessibilitySettings),
                keyEquivalent: ""
            )
            grantItem.target = self
            menu.addItem(grantItem)
            menu.addItem(NSMenuItem.separator())
        }

        let aboutItem = NSMenuItem(
            title: "About MCSC",
            action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)),
            keyEquivalent: ""
        )
        aboutItem.target = NSApp
        menu.addItem(aboutItem)

        let settingsItem = NSMenuItem(title: "Settings…", action: #selector(showSettings), keyEquivalent: ",")
        settingsItem.keyEquivalentModifierMask = [.command]
        settingsItem.target = self
        menu.addItem(settingsItem)

        menu.addItem(NSMenuItem.separator())
        menu.addItem(NSMenuItem(title: "Quit MCSC", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))

        statusItem?.menu = menu
    }

    @objc private func openAccessibilitySettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    func applicationShouldHandleReopen(_: NSApplication, hasVisibleWindows _: Bool) -> Bool {
        showSettings()
        return true
    }

    @objc private func showSettings() {
        guard let viewModel else { return }
        if settingsController == nil {
            let controller = SettingsWindowController(viewModel: viewModel)
            controller.onWindowWillClose = { [weak self] in
                self?.settingsController = nil
            }
            settingsController = controller
        }
        settingsController?.show()
    }

    func applicationWillTerminate(_: Notification) {
        DockLatchProbe.stopMonitoring()
        viewModel?.stop()
        accessibilityPollTimer?.invalidate()
        accessibilityPollTimer = nil

        if let observer = sleepObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
        if let observer = wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(observer)
        }
    }
}
