import Cocoa

/// Represents a 2D screen coordinate in Quartz / AX space (origin top-left of primary screen).
typealias AXPoint = CGPoint

/// Represents a 2D screen coordinate in Cocoa space (origin bottom-left of primary screen).
typealias CocoaPoint = CGPoint

/// Shared coordinate-space transformation helpers bridging Quartz/Accessibility
/// coordinates (top-left origin) and Cocoa screen coordinates (bottom-left origin).
enum ScreenGeometry {
    /// Primary display height (in Cocoa points), used as reference for Y-axis inversion.
    static var primaryScreenHeight: CGFloat {
        NSScreen.screens.first?.frame.height ?? 0
    }

    /// Converts a Cocoa NSScreen frame to AX/Quartz bounds (origin top-left).
    static func axBounds(for screen: NSScreen, primaryHeight: CGFloat = primaryScreenHeight) -> CGRect {
        CGRect(
            x: screen.frame.origin.x,
            y: primaryHeight - screen.frame.origin.y - screen.frame.height,
            width: screen.frame.width,
            height: screen.frame.height
        )
    }

    /// Converts a Cocoa NSScreen visibleFrame (excluding menu bar and dock) to AX/Quartz bounds (origin top-left).
    static func axVisibleBounds(for screen: NSScreen, primaryHeight: CGFloat = primaryScreenHeight) -> CGRect {
        let visible = screen.visibleFrame
        return CGRect(
            x: visible.origin.x,
            y: primaryHeight - visible.origin.y - visible.height,
            width: visible.width,
            height: visible.height
        )
    }

    /// AX/Quartz bounds a window may occupy when it is being **filled** or
    /// **snapped** to the screen.
    ///
    /// `visibleFrame` is the wrong source for that job. It excludes the
    /// Dock's strip whenever the Dock is pinned — correct, the Dock really
    /// does own that space. But it *also* excludes the strip when the Dock is
    /// set to auto-hide and the system is holding a **stale** reservation: the
    /// macOS 27 desync between `com.apple.dock` and `com.apple.WindowManager`
    /// where the Dock bar is hidden but the layout still reserves ~113 pt for
    /// it. Sizing a window to `visibleFrame` in that state leaves a dead band
    /// at the bottom of the screen and the window can never be filled edge to
    /// edge.
    ///
    /// An auto-hiding Dock *overlays* the screen and reserves nothing, so
    /// only the menu bar is off limits. The Dock's own strip is therefore
    /// ignored whenever `dockAutoHides` is `true`.
    ///
    /// Every sighting of the stale reservation is reported via
    /// `AppLogger.dock` (rate-limited) so the latch can be diagnosed after the
    /// fact from `~/Library/Logs/MCSC/diagnostic_report.jsonl`; see
    /// `docs/DIAGNOSTICS.md`.
    static func axFillBounds(
        for screen: NSScreen,
        dockAutoHides: Bool,
        primaryHeight: CGFloat = primaryScreenHeight
    ) -> CGRect {
        guard dockAutoHides else {
            // Pinned Dock: the reservation is real, keep excluding it.
            return axVisibleBounds(for: screen, primaryHeight: primaryHeight)
        }
        let screenAX = axBounds(for: screen, primaryHeight: primaryHeight)
        let menuBar = menuBarFrame(for: screen, primaryHeight: primaryHeight)
        let top = max(screenAX.minY, menuBar?.maxY ?? screenAX.minY)
        let bounds = CGRect(
            x: screenAX.minX,
            y: top,
            width: screenAX.width,
            height: screenAX.maxY - top
        )
        // Dock latch diagnostics: the stale reservation shows up as a non-zero
        // gap between the screen's bottom edge and `visibleFrame.minY` while
        // autohide is on. Report it (issue happened + MCSC compensated it).
        let staleReservation = screen.frame.minY.distance(to: screen.visibleFrame.minY)
        if staleReservation > staleReservationLogThreshold {
            logStaleDockReservation(points: staleReservation, on: screen)
        }
        return bounds
    }

    // MARK: - Dock latch diagnostics (113 pt stale autohide reservation)

    /// Matches `DockLatchProbe.latchThreshold` so healthy 0-1 pt hot-edge padding is not logged.
    private static let staleReservationLogThreshold: CGFloat = 10
    private static var lastStaleReservationLogTime: Double = 0
    private static var lastHotEdgeClampLogTime: Double = 0
    private static let latchLogInterval: Double = 10

    private static func logStaleDockReservation(points: CGFloat, on screen: NSScreen) {
        let now = CACurrentMediaTime()
        guard now - lastStaleReservationLogTime >= latchLogInterval else { return }
        lastStaleReservationLogTime = now
        let displayID = (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? Int) ?? -1
        // swiftlint:disable:next line_length
        AppLogger.dock
            .warning(
                "Dock latch: stale reservation of \(points, privacy: .public)pt on display \(displayID, privacy: .public); fill bounds compensated."
            )
    }

    /// Threshold from bottom edge of screen (in points) that could trigger the Dock's
    /// hot-edge reveal sensor when Dock autohide is enabled.
    static let dockHotEdgeTriggerThreshold: CGFloat = 8

    /// Clamps an AX coordinate point away from the bottom hot edge to prevent
    /// synthetic cursor movements or warps from inadvertently triggering Dock reveal.
    /// Each actual clamp is reported via `AppLogger.dock` (rate-limited) as a
    /// prevented-latch sighting: an unclamped warp during a Dock autohide
    /// transition is one of the triggers of the ~113 pt stale reservation.
    static func clampAwayFromDockHotEdge(_ point: CGPoint) -> CGPoint {
        guard let screen = screenContaining(axPoint: point) else { return point }
        let bounds = axBounds(for: screen)
        var clamped = point
        if clamped.y >= bounds.maxY - dockHotEdgeTriggerThreshold {
            clamped.y = bounds.maxY - (dockHotEdgeTriggerThreshold + 4)
            logDockHotEdgeClamp(from: point.y, to: clamped.y)
        }
        return clamped
    }

    private static func logDockHotEdgeClamp(from originalY: CGFloat, to clampedY: CGFloat) {
        let now = CACurrentMediaTime()
        guard now - lastHotEdgeClampLogTime >= latchLogInterval else { return }
        lastHotEdgeClampLogTime = now
        AppLogger.dock
            .info(
                "Dock latch guard: cursor warp clamped from Dock hot edge (y \(originalY, privacy: .public) → \(clampedY, privacy: .public))."
            )
    }

    /// Returns the AX/Quartz bounds of the macOS menu bar on `screen` if present.
    /// Returns `nil` for secondary screens that do not display a menu bar.
    static func menuBarFrame(for screen: NSScreen, primaryHeight: CGFloat = primaryScreenHeight) -> CGRect? {
        let topDiff = screen.frame.maxY - screen.visibleFrame.maxY
        let height: CGFloat
        if topDiff > 0 {
            height = topDiff
        } else if screen == NSScreen.screens.first || NSScreen.screensHaveSeparateSpaces {
            let safeTop = screen.safeAreaInsets.top
            height = safeTop > 0 ? safeTop : NSStatusBar.system.thickness
        } else {
            return nil
        }
        guard height > 0 else { return nil }

        let screenAX = axBounds(for: screen, primaryHeight: primaryHeight)
        return CGRect(
            x: screenAX.minX,
            y: screenAX.minY,
            width: screenAX.width,
            height: height
        )
    }

    /// `true` when `point` (in Quartz/AX coords) lies within the macOS menu bar region of any display.
    static func isMenuBarRegion(at point: AXPoint) -> Bool {
        guard let screen = screenContaining(axPoint: point),
              let menuBar = menuBarFrame(for: screen) else {
            return false
        }
        return menuBar.contains(point)
    }

    /// Returns the NSScreen whose AX bounds contain `point` (Quartz coords).
    static func screenContaining(axPoint point: AXPoint) -> NSScreen? {
        let primaryHeight = primaryScreenHeight
        return NSScreen.screens.first(where: {
            axBounds(for: $0, primaryHeight: primaryHeight).contains(point)
        }) ?? NSScreen.main ?? NSScreen.screens.first
    }

    /// Converts a Quartz/AX point to Cocoa screen coordinates (origin bottom-left).
    static func cocoaPoint(for axPoint: AXPoint, primaryHeight: CGFloat = primaryScreenHeight) -> CocoaPoint {
        CGPoint(x: axPoint.x, y: primaryHeight - axPoint.y)
    }

    /// Converts a Quartz/AX screen point into a Cocoa screen origin that centers
    /// a panel of `panelSize` on the point, clamped so the panel never leaves the
    /// display that contains it.
    static func cocoaAnchorPoint(for point: AXPoint, panelSize: CGSize) -> CocoaPoint {
        let primaryHeight = primaryScreenHeight
        let halfW = panelSize.width / 2.0
        let halfH = panelSize.height / 2.0

        var x = point.x - halfW
        var y = (primaryHeight - point.y) - halfH

        let centerCocoa = CGPoint(x: point.x, y: primaryHeight - point.y)
        let screen = NSScreen.screens.first(where: { $0.frame.contains(centerCocoa) })
            ?? screenContaining(axPoint: point)
            ?? NSScreen.screens.first
        if let frame = screen?.frame {
            x = min(max(x, frame.minX), frame.maxX - panelSize.width)
            y = min(max(y, frame.minY), frame.maxY - panelSize.height)
        }
        return CGPoint(x: x, y: y)
    }
}
