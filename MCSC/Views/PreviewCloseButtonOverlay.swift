import Cocoa

/// Protocol governing the Mission Control close/action button overlay.
@MainActor
protocol PreviewCloseButtonOverlayProtocol: FloatingOverlayProtocol {
    var currentAXRect: CGRect { get }
    func show(for previewFrame: CGRect, closeButtonFrame: CGRect?, mode: PreviewCloseButtonOverlay.Mode)
    func show(at windowBounds: CGRect, mode: PreviewCloseButtonOverlay.Mode)
    func setMode(_ mode: PreviewCloseButtonOverlay.Mode)
    func setHovered(_ isHovered: Bool)
}

extension PreviewCloseButtonOverlayProtocol {
    func show(for previewFrame: CGRect, mode: PreviewCloseButtonOverlay.Mode = .close) {
        show(for: previewFrame, closeButtonFrame: nil, mode: mode)
    }

    func show(at windowBounds: CGRect) {
        show(at: windowBounds, mode: .close)
    }
}

/// A lightweight, floating overlay panel that anchors an action button
/// (`xmark.circle.fill` for Close, `minus.circle.fill` for Minimize, and a
/// purple `xmark.circle.fill` with a white cross for Force Quit) cleanly
/// aligned to Mission Control window preview cards.
@MainActor
final class PreviewCloseButtonOverlay: PreviewCloseButtonOverlayProtocol {
    /// The action the hover button represents, plus its visual treatment.
    ///
    /// Data-driven like `CursorFeedbackMode`: adding a new action is a
    /// `case` plus its descriptors (symbol name, accessibility label, palette).
    /// `CaseIterable` keeps the mode set enumerable for callers that need to
    /// walk it (e.g. building the action dispatch table).
    enum Mode: CaseIterable {
        case close
        case minimize
        case quit
        case fullscreen
        case eject

        /// SF Symbol name rendered by `NSImage(systemSymbolName:)`.
        var symbolName: String {
            switch self {
            case .close: "xmark.circle.fill"
            case .minimize: "minus.circle.fill"
            case .quit: "xmark.circle.fill"
            case .fullscreen: "arrow.down.left.and.arrow.up.right.circle.fill"
            case .eject: "eject.circle.fill"
            }
        }

        /// Stable name used in diagnostics.
        var debugName: String {
            switch self {
            case .close: "close"
            case .minimize: "minimize"
            case .quit: "quit"
            case .fullscreen: "fullscreen"
            case .eject: "eject"
            }
        }

        /// Accessibility description of the action the symbol represents.
        var accessibilityDescription: String {
            switch self {
            case .close: "Close Window"
            case .minimize: "Minimize Window"
            case .quit: "Force Quit"
            case .fullscreen: "Toggle Fullscreen"
            case .eject: "Eject Volume"
            }
        }

        /// Tint palette painted through the symbol. `nil` keeps the system
        /// multicolor default.
        var paletteColors: [NSColor]? {
            switch self {
            case .close: nil
            case .minimize: [.black, .systemYellow]
            case .quit: [.white, .systemPurple]
            case .fullscreen: [.black, .systemGreen]
            case .eject: [.white, .systemOrange]
            }
        }
    }

    /// Resting visual and interactive dimension of the close button.
    static let buttonDimension: CGFloat = 32.0

    /// Padding (in points) kept between the visible button and the screen edge
    /// when the derived position would fall outside it. The transparent bleed
    /// margin of the hosting panel may overhang the screen edge by design; only
    /// the visible button bounds are clamped.
    static let screenEdgePadding: CGFloat = 4.0

    /// Total dimension of the backing `NSPanel` (hosted view plus bleed margin).
    static var panelDimension: CGFloat {
        OverlayPanelFactory.panelDimension(forContentDimension: buttonDimension)
    }

    private var panel: NSPanel?
    private var buttonView: CloseButtonView?

    private(set) var isVisible = false
    private var deferredOrderOutTimer: Timer?

    /// Space / display invalidation observers. Long-lived panels are recreated
    /// on these transitions (see `resetPanel()`).
    private var spaceChangeObserver: (any NSObjectProtocol)?
    private var screenChangeObserver: (any NSObjectProtocol)?
    private var wakeObserver: (any NSObjectProtocol)?

    init() {
        // Panel creation is deferred to the first show() call so no
        // layer-backed NSPanel (and its GPU/IOSurface buffers) exists
        // until the feature is actually used.
        //
        // macOS 27: a panel that survives a Space switch, a display
        // reconfiguration or a wake can silently lose its `.canJoinAllSpaces`
        // membership inside the WindowServer. AppKit still reports the window
        // as visible and `orderFrontRegardless()` still succeeds, but the
        // panel is never composited on the new Space — the button simply
        // never appears. A freshly created panel is re-admitted correctly, so
        // every such transition drops the panel and the next `show()` builds
        // a new one on the active Space.
        spaceChangeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.activeSpaceDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resetPanel(reason: "space change")
            }
        }
        screenChangeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resetPanel(reason: "screen parameters changed")
            }
        }
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.resetPanel(reason: "wake")
            }
        }
    }

    deinit {
        deferredOrderOutTimer?.invalidate()
        if let spaceChangeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(spaceChangeObserver)
        }
        if let wakeObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver)
        }
        if let screenChangeObserver {
            NotificationCenter.default.removeObserver(screenChangeObserver)
        }
    }

    /// Drops the backing panel so the next `show()` recreates it on the active
    /// Space. Cheap (one 64×64 window) and only runs on space/display/wake
    /// transitions — never per hover.
    private func resetPanel(reason: String) {
        guard panel != nil else { return }
        AppLogger.missionControl.debug(
            "PreviewCloseButtonOverlay: rebuilding panel after \(reason, privacy: .public)"
        )
        deferredOrderOutTimer?.invalidate()
        deferredOrderOutTimer = nil
        panel?.orderOut(nil)
        panel = nil
        buttonView = nil
        isVisible = false
        currentAXRect = .zero
    }

    private func setupPanel() {
        let buttonRect = NSRect(x: 0, y: 0, width: Self.buttonDimension, height: Self.buttonDimension)
        let button = CloseButtonView(frame: buttonRect)
        let container = OverlayBleedContainerView(hostedView: button)

        let panel = OverlayPanelFactory.createPanel(
            contentRect: container.frame,
            ignoresMouseEvents: false
        )

        panel.contentView = container
        self.buttonView = button
        self.panel = panel
    }

    /// Current button bounding box in AX/Quartz coordinates (for hit testing).
    private(set) var currentAXRect: CGRect = .zero

    /// Positions and displays the close button overlay.
    ///
    /// Centers the button over the native close button when `closeButtonFrame` is provided,
    /// or centers over the top-left vertex `(previewFrame.minX, previewFrame.minY)` matching
    /// macOS Mission Control preview thumbnail conventions. Clamps position within active screen bounds.
    ///
    /// - Parameters:
    ///   - previewFrame: The visual bounds of the Mission Control preview tile in AX coordinates.
    ///   - closeButtonFrame: Optional frame of the native close button for sub-pixel alignment.
    ///   - mode: The action mode to display (e.g. `.close`, `.minimize`, `.quit`, `.fullscreen`).
    func show(for previewFrame: CGRect, closeButtonFrame: CGRect? = nil, mode: Mode = .close) {
        // Lazily create the panel on first use so no GPU-backed layer
        // tree exists until the feature is actually triggered.
        if panel == nil {
            setupPanel()
        }
        guard let panel else { return }

        let primaryHeight = ScreenGeometry.primaryScreenHeight
        let halfDim = Self.buttonDimension / 2.0

        let axX: CGFloat
        let axY: CGFloat
        if let closeButtonFrame, !closeButtonFrame.isEmpty {
            axX = closeButtonFrame.midX - halfDim
            axY = closeButtonFrame.midY - halfDim
        } else {
            axX = previewFrame.minX - halfDim
            axY = previewFrame.minY - halfDim
        }

        let buttonAXRect = CGRect(
            x: axX,
            y: axY,
            width: Self.buttonDimension,
            height: Self.buttonDimension
        )

        var cocoaX = buttonAXRect.origin.x
        var cocoaY = primaryHeight - buttonAXRect.origin.y - Self.buttonDimension

        let targetScreen = NSScreen.screens.first(where: {
            ScreenGeometry.axBounds(for: $0, primaryHeight: primaryHeight).contains(previewFrame.origin)
        }) ?? ScreenGeometry.screenContaining(axPoint: previewFrame.origin) ?? NSScreen.main ?? NSScreen.screens.first

        if let screenFrame = targetScreen?.frame {
            let pad = Self.screenEdgePadding
            cocoaX = min(max(cocoaX, screenFrame.minX + pad), screenFrame.maxX - Self.buttonDimension - pad)
            cocoaY = min(max(cocoaY, screenFrame.minY + pad), screenFrame.maxY - Self.buttonDimension - pad)
        }

        // Position the panel so the centered button rests at (cocoaX, cocoaY).
        // The panel intentionally extends the bleed margin past the clamped
        // button bounds; the margin is fully transparent (its hit test returns
        // nil), so an off-screen overhang cannot draw or intercept anything.
        let bleed = OverlayPanelFactory.defaultBleedMargin
        let targetRect = NSRect(
            x: cocoaX - bleed,
            y: cocoaY - bleed,
            width: Self.panelDimension,
            height: Self.panelDimension
        )

        currentAXRect = CGRect(
            x: cocoaX,
            y: primaryHeight - cocoaY - Self.buttonDimension,
            width: Self.buttonDimension,
            height: Self.buttonDimension
        )

        panel.setFrame(targetRect, display: true)
        buttonView?.setMode(mode, animated: false)

        deferredOrderOutTimer?.invalidate()
        deferredOrderOutTimer = nil

        panel.ignoresMouseEvents = false
        panel.alphaValue = 1.0
        panel.orderFrontRegardless()
        if !isVisible {
            isVisible = true
            // The bounce plays only on the first appearance. Re-anchoring the
            // button while it is already visible stays deliberately quiet so
            // it does not re-bounce while tracking the cursor across previews.
            if let buttonView {
                OverlayAnimator.applyAppear(on: buttonView)
            }
        }
    }

    /// Positions and displays the close button overlay for a window/preview frame.
    func show(at windowBounds: CGRect, mode: Mode = .close) {
        show(for: windowBounds, closeButtonFrame: nil, mode: mode)
    }

    func setMode(_ mode: Mode) {
        buttonView?.setMode(mode, animated: true)
    }

    /// Reflects mouse-over state on the anchor button with a scale animation.
    /// Driven by the service's input event tap (AppKit tracking areas don't
    /// fire while this app is inactive behind Mission Control).
    func setHovered(_ isHovered: Bool) {
        buttonView?.setHovered(isHovered)
    }

    /// Hides the overlay panel.
    func hide() {
        hide(immediateOrderOut: false)
    }

    /// Hides the overlay panel.
    /// - Parameter immediateOrderOut: When `true`, removes the panel from WindowServer immediately.
    ///   When `false` (default), sets `alphaValue = 0` and `ignoresMouseEvents = true` to preserve
    ///   window list stability during Mission Control transitions, deferring `orderOut` until idle.
    func hide(immediateOrderOut: Bool) {
        guard isVisible else { return }
        isVisible = false
        currentAXRect = .zero

        guard let panel else { return }
        panel.ignoresMouseEvents = true
        panel.alphaValue = 0

        deferredOrderOutTimer?.invalidate()
        if immediateOrderOut {
            panel.orderOut(nil)
            deferredOrderOutTimer = nil
        } else {
            // Keep window allocated and hidden with alpha=0 during active Mission Control
            // transitions. WindowServer window list stays undisturbed (zero 'Model window order
            // changed' churn emitted to WindowManager). Defer real orderOut until 1.5s idle.
            deferredOrderOutTimer = Timer.scheduledCommon(
                interval: 1.5,
                repeats: false,
                tolerance: 0.1
            ) { [weak self] _ in
                self?.panel?.orderOut(nil)
                self?.deferredOrderOutTimer = nil
            }
        }
    }
}

// MARK: - CloseButtonView

@MainActor
final class CloseButtonView: NSView {
    /// The symbol image view rendered inside the button.
    private let imageView = NSImageView()
    private(set) var isHovered = false
    private(set) var currentMode: PreviewCloseButtonOverlay.Mode = .close

    private var colorChangeObserver: (any NSObjectProtocol)?

    deinit {
        if let colorChangeObserver {
            NotificationCenter.default.removeObserver(colorChangeObserver)
        }
    }

    /// Cache of rendered action symbols, keyed by mode. Populated lazily so
    /// each symbol is rasterized at most once and reused across hovers.
    private var imageCache: [PreviewCloseButtonOverlay.Mode: NSImage] = [:]

    /// Returns the cached — or freshly rendered — symbol image for `mode`.
    private func image(for mode: PreviewCloseButtonOverlay.Mode) -> NSImage? {
        if let cached = imageCache[mode] {
            return cached
        }
        guard let image = makeSymbolImage(for: mode) else { return nil }
        imageCache[mode] = image
        return image
    }

    /// Builds the SF Symbol image for `mode`: semibold 24 pt, tinted with the
    /// mode's palette (or the system multicolor default).
    private func makeSymbolImage(for mode: PreviewCloseButtonOverlay.Mode) -> NSImage? {
        SymbolImageFactory.make(
            symbolName: mode.symbolName,
            description: mode.accessibilityDescription,
            paletteColors: mode.paletteColors
        )
    }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        setupImageView()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        wantsLayer = true
        setupImageView()
    }

    private func setupImageView() {
        wantsLayer = true
        layer?.cornerRadius = bounds.width / 2.0
        layer?.masksToBounds = false
        layer?.shadowColor = NSColor.black.cgColor
        layer?.shadowOpacity = 0.25
        layer?.shadowRadius = 4.0
        layer?.shadowOffset = CGSize(width: 0, height: -1)
        // Explicit shadow path eliminates offscreen CoreAnimation render passes
        layer?.shadowPath = CGPath(ellipseIn: bounds, transform: nil)

        // On macOS 27+, apply Liquid Glass dynamic backdrop with interactive responsiveness
        if #available(macOS 27.0, *),
           let glassClass = NSClassFromString("NSGlassEffectView") as? NSView.Type {
            let glassView = glassClass.init(frame: bounds)
            glassView.wantsLayer = true
            glassView.layer?.cornerRadius = bounds.width / 2.0
            glassView.layer?.cornerCurve = .continuous
            glassView.layer?.masksToBounds = true
            glassView.autoresizingMask = [.width, .height]
            glassView.setValue(true, forKey: "effectIsInteractive")
            addSubview(glassView)
        } else {
            let effectView = NSVisualEffectView(frame: bounds)
            effectView.material = .hudWindow
            effectView.blendingMode = .behindWindow
            effectView.state = .active
            effectView.wantsLayer = true
            effectView.layer?.cornerRadius = bounds.width / 2.0
            effectView.layer?.cornerCurve = .continuous
            effectView.layer?.masksToBounds = true
            effectView.autoresizingMask = [.width, .height]
            addSubview(effectView)
        }

        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.wantsLayer = true
        imageView.image = image(for: .close)

        imageView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(imageView)

        NSLayoutConstraint.activate([
            imageView.centerXAnchor.constraint(equalTo: centerXAnchor),
            imageView.centerYAnchor.constraint(equalTo: centerYAnchor),
            imageView.widthAnchor.constraint(equalToConstant: 28),
            imageView.heightAnchor.constraint(equalToConstant: 28)
        ])

        colorChangeObserver = NotificationCenter.default.addObserver(
            forName: NSColor.systemColorsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.imageCache.removeAll()
            }
        }
    }

    func setMode(_ mode: PreviewCloseButtonOverlay.Mode, animated: Bool = false) {
        guard mode != currentMode else { return }
        currentMode = mode
        guard let image = image(for: mode) else { return }

        if animated {
            OverlayAnimator.applyModeChange(to: image, on: imageView)
        } else {
            imageView.image = image
        }
    }

    /// Cleans up running animations and the image cache.
    func reset() {
        imageView.layer?.removeAllAnimations()
        layer?.removeAllAnimations()
        imageCache.removeAll()
    }

    // MARK: - Hover State (driven by MissionControlHoverService event tap)

    /// Scales the button up while the cursor is over it and back to resting
    /// size when it leaves.
    func setHovered(_ hovered: Bool) {
        guard hovered != isHovered else { return }
        isHovered = hovered
        OverlayAnimator.applyHover(on: self, hovered: hovered)
    }
}
