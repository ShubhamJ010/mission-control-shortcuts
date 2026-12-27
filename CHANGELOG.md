# Changelog

## 0.9.0 (27 Dec 2026)

- **Dock Autohide Latch Detection & Auto-Recovery**: Detects the macOS 27 ~113-118 pt stale Dock autohide reservation via `DockLatchProbe` and recovers it with a guarded System Events `autohide` off/on pulse without killing Dock. Adds `NSAppleEventsUsageDescription`, handles Automation TCC denial (`-1743`) without retrying every heartbeat, restores `autohide` to `true` on script error or app termination mid-pulse, defers MC event-tap teardown `1.2 s` on exit to avoid Dock/WindowManager contention, and starts monitoring only after `ShortcutViewModel` installs `isMissionControlActiveProvider`.
- **Non-Blocking Volume Enumeration & Eject Fix**: Moves `MountedVolumeService` mount scans off the main thread onto a utility queue using `getfsstat(MNT_NOWAIT)` and `MNT_LOCAL` filtering so stale network/FUSE/cloud mounts never freeze the UI. Adds `start()`/`stop()` protocol lifecycle methods and `pendingRefresh` coalescing. Resolves `mountPath` before closing the preview window on `.close` (auto-eject) and `.eject` so eject succeeds on the first click.
- **Mission Control Modifier Resync & Quiescent Keyboard Tap**: Resyncs modifier flags on Mission Control entry, tap install/re-enable, and click so preview close buttons never stay stuck on minimize/fullscreen/quit. Adds an `OSAllocatedUnfairLock`-backed quiescent guard to `MCKeyboardTapService` checked before `NSEvent`/`DispatchQueue.main.sync` during the exit-backoff window.
- **Launch at Login Fix (macOS 27.3)**: Switches `LaunchAtLoginService.unregister()` from async completion to synchronous `try service.unregister()` so `GeneralSettingsPane` reads the updated status immediately instead of snapping the checkbox back ON.
- **Reopen Opens Settings**: Adds `applicationShouldHandleReopen(_:hasVisibleWindows:)` in `AppDelegate` so reopening an already-running MCSC instance from Spotlight, Finder, or `open -a MCSC` opens Settings.
- **Force-Quit & Docs**: Hides windows immediately on force-quit and removes all matching PID previews on `.quit`. Documents optional Dock autohide `defaults` workaround in `README.md`, adds `0.9.0` / `0.8.4` `xctrace` 27.3 profiling baseline in `docs/PERFORMANCE.md`, and documents the Dock latch ADR.

## 0.8.4 (06 Nov 2026)

- **PiP and Floating Windows Are No Longer Targets**: Browser picture-in-picture windows (Zen, Dia, Arc, Safari) and always-on-top media panels (floatyMPV) have no title bar, so the 28 pt title-bar strip was video content and gestures fired window actions on them. `WindowComponentClassifier` now rejects any window at CoreGraphics layer 3 or above before target resolution, title-bar hover, or Mission Control tracking. Detection is layer-based because AX metadata differs per browser (Zen reports `AXStandardWindow`, Dia reports `AXSystemDialog`). On by default with no settings UI; change it from Terminal with `defaults write sj010.MCSC mcsc.windowComponents.ignoreFloating -bool false` or opt an app back in with `mcsc.windowComponents.allow.<bundleID>`. See `docs/adr/0001-window-components.md`.
- **macOS Menu Bar Target Exclusion**: The macOS menu bar is excluded from targeting via geometry, element, and window checks. Gestures or holds starting in the menu bar no longer trigger title-bar or hold actions outside Mission Control.
- **Stable Code Signing for Development Builds**: `make` now signs with a local self-signed `MCSC-Dev` identity when one exists, and clears the project's `DEVELOPMENT_TEAM` for it. Previously every build was ad-hoc signed, so the designated requirement was the cdhash and each rebuild invalidated the Accessibility (TCC) grant. The requirement is now `identifier "sj010.MCSC" and certificate root = H"…"`, which survives rebuilds. Create the identity once with `make signing-identity`; see `scripts/create-signing-identity.sh`.

## 0.8.3 (22 Oct 2026)

- **Overlay Panels Rebuilt After Space Changes**: Fixed the Mission Control preview close button and the cursor feedback HUD disappearing on Desktops other than the one they were first shown on. A long-lived `.canJoinAllSpaces` panel could silently lose its Space membership in the WindowServer after a Space switch, display reconfiguration, or wake — AppKit still reported it as ordered in with full alpha, but nothing was composited. Both overlays now drop their panel on `activeSpaceDidChange`, `didChangeScreenParameters`, and `didWake`, and lazily build a fresh one (re-admitted on the active Space) on the next show. Event-driven only: no polling, no work per hover, and the rendered symbol cache survives.
- **Dock AXObserver Reconnect**: MCSC re-attaches its Dock Accessibility observer when `com.apple.dock` restarts, so Dock-anchored shortcuts and Dock hot-zone tracking keep working after a Dock crash or `killall Dock`.
- **Single Lightweight Animation Engine**: Removed the "Reduced Animation Overhead" setting and the native SF Symbol Effects backend entirely. Every overlay animation — the Mission Control preview close button and the cursor feedback flash — now runs through the consolidated CoreAnimation engine `OverlayAnimator` (`MCSC/Views/OverlayAnimator.swift`). The `OverlayAnimationStrategy` protocol, `OverlayAnimationFactory`, `OptimizedOverlayAnimationStrategy`, and `NativeSymbolEffectAnimationStrategy` were collapsed into that single stateless helper, dropping the `Symbols.framework` dependency (and its Metal/IOSurface texture pools), the strategy injection plumbing, and the "restart MCSC to apply" prompt.
- **Feedback Descriptor Moved to the Models Layer**: `CursorFeedbackOverlay.Mode` is now the standalone `CursorFeedbackMode` type (`MCSC/Models/CursorFeedbackMode.swift`), and `OverlayAnimationStyle` moved alongside it. Three layers consume the descriptor — the overlay that renders it, the shared animation engine, and the action routers that pick a mode for a gesture — so it no longer lives nested inside a View. The now-dead `entryAnimation` and `replaceTransition` descriptors (which only drove native symbol effects) were removed.
- **Mission Control Multi-Space Preview Tile Fallback**: Resolved an issue where window preview close buttons failed to display over Finder and other app windows on secondary spaces (such as Desktop 2). Because macOS 27 WindowManager maintains preview tile `AXButton` elements for all spaces simultaneously, direct coordinate hit-tests frequently hit off-screen tiles from inactive spaces; restored `findMatchingPreviewTile` hierarchy scanning to match tiles against active desktop window IDs.
- **Space Transition RunLoop Scheduling**: Updated `MissionControlHoverService.armSpaceTransitionTimeout` to use `Timer.scheduledCommon` with tolerance, ensuring space transition timeout debouncing fires reliably while tracking runloops are active.

## 0.8.2 (18 Oct 2026)

- **Unified Shortcut Routing Across Modifiers**: Fixed an issue in `ShortcutActionRouter` where window sizing shortcuts (`Fill Screen`, `Small and Center`, `Larger`, `Smaller`, `Left Cycle Snap`, `Right Cycle Snap`) and desktop navigation (`Next Desktop`, `Previous Desktop`) failed to trigger when assigned without Shift (e.g. `⌘ Return`, `⌘ '`, `⌘ =`, `⌘ -`, `⌘ ←`, `⌘ →`, `⌘ L`, `⌘ K`). Decomposed and unified action dispatch so all configured actions route reliably with or without Shift.
- **Desktop Navigation Grab Point Calibration**: Refined the synthetic cursor grab location in `MoveWindowToDesktopAction` (`DesktopNavigationActions.swift`) when dragging a window between Spaces. The synthetic cursor dynamically resolves the window's traffic lights via Accessibility and grabs directly to the right of the green zoom/fullscreen button (`maxX + 5`), centered vertically in the title bar. This resolves cursor misplacement on the far-left border and avoids window resize handles without overlapping controls.
- **Decoupled Tab Actions & Smart Tab Closing**: Replaced legacy `isTabShortcutsEnabled` with `isSmartTabCloseEnabled`. When enabled, `Close Tab` and `Close Window` share the same shortcut; when disabled, users can bind `Close Tab`, `New Tab`, and `Reopen Tab` independently. Enforced strict `TargetingScope` resolution (`.singular` for windows/tabs, `.wholeApp` for Dock icons) and added `NewWindowAppAction` with foreground process activation before shortcut posting.
- **Mission Control Two-Finger Swipe & Multi-Space Isolation**: Restored two-finger trackpad swipe gestures in Mission Control by decoupling trackpad hardware deltas from Space transition suppression, while maintaining strict macOS 27 SkyLight multi-display Space isolation (`CGSMainConnectionID`, `CGSCopySpacesForWindows`).

## 0.8.1 (2 Oct 2026)

- **Consolidated Window Cycle Snapping**: Replaced discrete half and third snap actions with `LeftCycleSnap` and `RightCycleSnap`. Cycling naturally sequences from Half Screen (50%) to Two-Thirds (66.6%) to One-Third (33.3%), with automatic memory and reset hysteresis (2.5 seconds) or current-frame inspection.
- **Unified Shortcuts Settings**: Merged the previously separate `Window` and `App` shortcuts settings panes into a clean, unified `ShortcutsPane` (`MCSC/Views/Settings/Panes/ShortcutsPane.swift`), grouping controls logically under Tab, Window, App, and Sizing sections.
- **Tab Shortcuts Grouping**: Relocated `New Tab` and `Reopen Tab` recorder rows directly under the `Tab` section alongside `Close Tab`, tying their UI enablement state to the "Enable Tab Shortcuts" toggle.
- **WindowServer Frame Clamping Fix**: Enhanced `AccessibilityService.setFrame(_:for:)` to re-apply the position attribute immediately after sizing, ensuring windows shrinking or moving rightward/downward are not clamped to previous dimensions by WindowServer. Added tolerance for `kAXErrorCannotComplete` during rapid animations.
- **Settings Defaults Restoration**: Fixed `GeneralSettingsPane.restoreDefaults` to properly reset `isQuitAppIfNoWindowsEnabled` to `false`.
- **UI Label Modernization**: Renamed "Reasonable Size" to "Small and Center" across settings panes, gesture menus, and feedback overlays to more accurately convey the 60% centered window sizing action.

## 0.8.0 (2 Oct 2026) — The macOS 27 Migration Milestone

This major release marks a transformative leap forward for MCSC, migrating the entire codebase from legacy **macOS 15 (Sequoia)** architectures directly to **macOS 27 (Golden Gate / Tahoe)** and targeting the **macOS 27 SDK** (`MACOSX_DEPLOYMENT_TARGET = 27.0`, `LSMinimumSystemVersion = 27.0`).

### Why Move from macOS 15 to macOS 27? Why This Change Is Monumental:

1. **WindowManager-Native Mission Control vs. Legacy Dock Exposé:**
   - *The Legacy Paradigm (macOS 15 and earlier):* Mission Control was historically composited and mediated almost entirely through `com.apple.dock` (Dock layer 20 overlay paired with Dock bar layer ≤18). Detection was fragile, requiring window-layer heuristics and expensive AX parent traversals to find window owners.
   - *The macOS 27 Paradigm:* Window management and Spaces overview have fully transitioned to `com.apple.WindowManager`, creating a full-screen overview at layer 19 and Spaces bar at layer 14.
   - *Direct AX `wid` Resolution:* In macOS 27, MCSC directly queries preview tiles for the target window ID (`wid`), bypassing multi-layer AX traversals, bounds fallbacks, and WindowServer IPC latency during cursor tracking.

2. **Native Liquid Glass Visual Material:**
   - Adopts Apple's macOS 27 Liquid Glass design system.
   - Preview hover buttons now leverage native `NSGlassEffectView` with `effectIsInteractive = true` and continuous squircle curvature (`layer.cornerCurve = .continuous`).
   - Paired with explicit CoreAnimation `shadowPath` caching, offscreen GPU rendering passes are completely eliminated while maintaining modern Apple design language.

3. **Retiring Legacy Availability Cascades & Symbol Effects:**
   - Dropped years of obsolete `#available(macOS 14, *)`, `15.*`, and `26.*` runtime cascades and fallback animation loops.
   - Native modern SF Symbol Effects (`.replace.magic`, `.wiggle.byLayer`, `.bounce.up.byLayer`, `.disappear.byLayer`) now run directly with zero fallback branches or runtime adapter overhead.

4. **Multi-Desktop Space Isolation & Space Management:**
   - Integrated macOS 27 space identification (`CGSGetActiveSpace`, `CGSCopySpacesForWindows`) with WindowManager state machines, preventing window ghosting across multi-display Spaces during overview transitions.

5. **Physical Press-Click vs. Multitouch Tap Disambiguation:**
   - Sophisticated pressure-based disambiguation (`pressure > 0.0`) in `DockInteractionSuppressor` separates mechanical mouse clicks from zero-pressure touch taps, allowing Dock context menus, secondary clicks, and native drag gestures to pass through unhindered.

6. **Swift 6 Concurrency & Robust Background Lifecycle:**
   - Fully isolated background dispatchers, workspace observers, and event taps using Swift 6 strict concurrency (`MainActor.assumeIsolated`, `nonisolated` synthesizers).

7. **Zero-Footprint Efficiency Maintained:**
   - Despite adopting next-generation OS capabilities, MCSC preserves its strict core mandate: idling at ~12.4 MB of RAM (well under the 13 MB hard ceiling) with 0% CPU.

### Included Changes:
- **Build & Toolchain:** Upgraded `MACOSX_DEPLOYMENT_TARGET` to `27.0` and `LSMinimumSystemVersion` to `27.0`.
- **Deploy Script:** Updated `deploy.sh` with automatic Xcode 27+ toolchain auto-discovery and macOS 27 build logging.
- **Documentation:** Fully updated `README.md`, `PERFORMANCE.md`, `ARCHITECTURE.md`, `SYMBOLS.md`, and `AI_CHEATSHEET.json` to reflect macOS 27.

## 0.7.3 (21 Sep 2026)

- **Preview Close Button Alignment & Intra-Thumbnail Hysteresis**: Anchored the hover close button to the native accessibility close button (`getPreviewCloseButtonFrame`) or top-left thumbnail vertex `(previewFrame.minX, previewFrame.minY)` matching native Mission Control preview conventions. Implemented preview tile hover hysteresis in `MissionControlHoverService` to prevent jitter and redundant AX hit-tests during cursor motion across the thumbnail.
- **macOS 27 Liquid Glass Overlay Button Styling**: Integrated AppKit `NSGlassEffectView` with `effectIsInteractive` and continuous squircle curvature for dynamic Liquid Glass styling, accompanied by explicit CoreAnimation `shadowPath` caching to eliminate offscreen render passes.
- **Swift 6 Concurrency & Lifecycle Hardening**: Isolated timer dispatches, sleep/wake notifications, and workspace observers in `AppDelegate` via `MainActor.assumeIsolated`. Isolated HID event synthesizer in `DesktopNavigationActions.SystemEffects` as `nonisolated`.
- **Test Harness Developer Directory Resolution**: Added dynamic developer directory and SDK detection in `Tests/run_tests.sh` supporting Xcode 27, standard Xcode installations, and `xcode-select` paths.
- **macOS 27 WindowManager Mission Control Support**: Integrated modern Mission Control detection targeting `com.apple.WindowManager` full-screen overlay (layer 19) alongside classic Dock overlay (layer 20 + layer ≤18). Automatic transition broadcasts keep activation state in sync with zero background polling overhead.
- **Direct Preview Tile Resolution via "wid"**: Added `AccessibilityService.getMissionControlPreviewTile(for:)` to resolve WindowManager AX preview tiles and their target window IDs, eliminating redundant AX parent traversals and avoiding WindowServer IPC bounds fallbacks.
- **Physical Press-Click vs. Tap Disambiguation**: Enhanced `DockInteractionSuppressor` to distinguish zero-pressure synthesized taps from physical mouse clicks (`pressure > 0.0`), allowing Dock context menus and right-clicks to pass through unobstructed.
- **Touch Session Hold Cancellation**: Added `.cancelled` state to `TwoFingerHoldDetector` wired via `onUserClick` callback, instantly canceling `Cmd` hold modifier upon physical clicks until fingers lift.
- **Window Actions & Closer Fallback Hardening**: `WindowCloser` and `MissionControlWindowActions` fall back to ⌘W keystroke directly targeted at the window PID if AX close button is not present (e.g. Electron apps).
- **Multi-Monitor Boundary Anchoring**: Improved `PreviewCloseButtonOverlay` target screen selection using `ScreenGeometry.screenContaining(axPoint:)` to prevent clamping to the primary monitor on secondary display edges.
- **Availability Cascades & Cleanup**: Pruned obsolete OS availability cascades across SF Symbol Effects and overlays for macOS 14+ deployment target.

## 0.7.2 (17 Sep 2026)

- **System Process & Dock Protection**: Introduced `isSafeTargetProcess` on `NSRunningApplication` guarding Force Quit, Quit, and Hide lifecycle actions across both window hover and Dock targets against acting on self (`NSRunningApplication.current`), `com.apple.dock`, or background non-regular system processes (`activationPolicy == .regular`).
- **Dock Item Target Resolution Hardening**: Strictly gated Dock target resolution to `AXApplicationDockItem` subrole, preventing separators, trash, and folder stacks from resolving to application targets.
- **Dock Region & Overlapping Window Routing**: Gated shortcuts over the Dock chrome only when target is `.none`, ensuring windows overlapping the Dock screen region remain interactive.
- **CF Memory & Architecture Cleanup**: Replaced direct unsafe CF array downcasts in `refreshDockFrame()` with safe `getAttributeValue` reads.

## 0.7.1 (8 Sep 2026)

- **Desktop Navigation Grab Point Refinement**: Adjusted the synthetic title-bar grab point for `MoveWindowToDesktopAction` (`origin.x + 5, origin.y + 12`) to sit closer to the left edge of the window, staying well clear of the traffic light cluster and preventing drag releases from landing on the red close button.
- **Automated Safe Accessibility Reset**: Made Accessibility permission reset via `tccutil` a safe, automated step in `deploy.sh` without requiring an explicit flag.

## 0.7.0 (8 Sep 2026)

- **Show Desktop Detection Fix**: Prevent `Show Desktop` (`com.apple.showdesktop.start` / `AXExposeShowDesktop`) from putting the app into a false Mission Control state or flashing preview overlays.
- **Overlay Instant Dismissal & Multitouch Memory Optimization**: Close button overlay dismisses immediately on exit keys (F3, Mission Control key, Ctrl+Up, Escape), clicks outside, or 3-finger touches throttled to 30 Hz. Kept `MultitouchService` lazy until gestures are active to preserve the 12.6 MB memory ceiling.
- **Background Window Title-Bar Gestures & App Activation**: Title-bar gestures now activate and raise background windows (`AccessibilityService.activate(app:window:)`) using `kAXRaiseAction` and window focusing. Deduplicated app activation logic across routing targets.
- **Overlay Flicker & Animation Hardening**: Eliminated stale frame flicker on rapid successive triggers by canceling in-flight layer animations, resetting transforms before entry, suppressing implicit `CATransaction` animations on image swaps, and clearing images upon dismissal.
- **Activation Routing & Rendering Optimizations**: Bring target applications frontmost for focus/sizing shortcuts and gestures, avoiding redundant AX hit-test IPC. Removed overlay layer shadows to eliminate offscreen GPU passes and reduce memory footprint.
- **Shortcut & Gesture Enhancements**: Removed obsolete Minimize All shortcut and simplified Unminimize label; added two-finger hold detector for Command modifier.

## 0.6.3-beta (26 Aug 2026)

- **Close All Tabs Removed**: The `Cmd+Shift+W` / `Cmd+swipe-left` "Close All Tabs" action is fully removed — `GestureAction.closeAllTabs`, `RoutedAction.closeAllTabs`, `CloseScope.allTabs`, and the `.closeAllTabs` cursor feedback mode (`rectangle.badge.xmark`) are gone. `Cmd+swipe-left` now defaults to **Close Window** (`.close` feedback), and the ⌘⇧W settings row, config key (`mcsc.shortcuts.cmdShiftW.enabled`), and its `WindowCloser` keystroke path are deleted.
- **Tab Shortcuts Now Gate Tab Actions**: `ShortcutActionRouter` respects `isTabShortcutsEnabled` for `Cmd+T` / `Cmd+Shift+T` (and `Cmd+W` close-tab routing) — disabling the tab-shortcuts toggle no longer leaves tab keystrokes active behind it.
- **Recorder Enable State**: `ShortcutRecorderField` gained an `isEnabled` property (dims the field, disables record/clear, cancels in-flight recording); `WindowShortcutsPane` now disables the tab recorder rows whenever the tab-shortcuts toggle is off, with a regression test covering both directions.
## 0.6.2-beta (25 Aug 2026)

- **Close Family Unified under WindowCloser**: All window-close paths (`Cmd+W` / swipe-left / pinch-in / force-quit variants) now route through a single `WindowCloser` helper; `Cmd+Shift+E` fallback path deprecated and removed.
- **Mission Control Detector Unification**: Detector now uses a single `markActive` entry point with self-correction for the stuck-true state; fixes false-positive active state after rapid space switches.
- **Lint Fixes**: `swiftformat` cleanup for `unusedArguments`, `consecutiveSpaces`, and `docComments` (0 violations).

## 0.6.1-beta (24 Aug 2026)

- **Gesture Settings Pane Rows Implemented**: The Gestures settings pane now renders a real row for every `GestureKind` instead of an empty stub — each row contains the primary-action popup (populated with that gesture's natural actions only), an enable `NSSwitch` accessory, and a stacked ⌘-variant action popup underneath, all wired to the existing `actionChanged` / `cmdActionChanged` / `toggleGestureEnabled` handlers and persisted via `mcsc.gestures.actions`.
- **Settings Pane Regression Suite**: New `Tests/SettingsPaneTests.swift` loads every settings pane for real and asserts the resulting AppKit control hierarchy (row counts per gesture kind, kind coverage/order, popup contents, switch wiring) by reading production state through `Mirror` reflection — no test-only hooks. This guards against the bug class introduced in e5375d2, where the pane compiled and tests passed while the Gestures UI silently rendered without rows.
- **Lint Hardening**: Settings pane test suite brought fully under SwiftLint + SwiftFormat CI gates (0 violations).

## 0.6.0-beta (24 Aug 2026)

- **Desktop-Switch Overlay Flash Fix**: Switching desktops (Ctrl+←/→ or three-finger swipe) no longer flashes the Mission Control hover close button or flips the app into a false "Mission Control active" state. The `activeSpaceDidChangeNotification` handler in `MissionControlHoverService` now recomputes the overlay only while Mission Control is actually open (`handleSpaceChange(at:)`), instead of unconditionally showing it over whatever window sat under the cursor for one frame.
- **Overlay Animation Strategy Cleanup**: One shared `OverlayAnimationStrategy` (zero-overhead CoreAnimation or native SF Symbol Effects) is built once at startup from UserDefaults and injected into every overlay, replacing per-overlay `isOptimized` flags. `OverlayAnimationFactory` deduplicates translation+scale keyframe groups; `NativeSymbolEffectAnimationStrategy` collapses the macOS 26 / 14 availability cascades into a single gated helper.
- **Performance Audit — Hot-Path IPC & Allocations**: Systematic audit of the running build (`footprint` / `heap` / `vmmap` / `sample`) with five fixes:
  - **Zero AX IPC while typing**: every `keyDown` previously paid an `AXUIElementCopyElementAtPosition` hit-test (plus title-bar/frontmost reads) before the router discarded it. A cheap allocation-free pre-filter (`ShortcutActionRouter.isShortcutCandidate`) now rejects plain typing and untracked keys before any Accessibility call. Verified: 1 `SLWindowListCopyWindowInfo` per 5 s idle sample (was 7–9; ~38 in 0.5.0-beta).
  - **Pre-thread-hop frame throttle**: `MultitouchFrameGate` throttles non-empty trackpad frames to 30 Hz inside the framework callback, before the array + closure allocation and main-queue hop (previously 60–120 wakeups/s, throttled only after crossing threads). Empty frames bypass the gate so finger-lift is observed instantly.
  - **Cached frontmost-app element**: `isFrontmostWindow` no longer re-creates its `AXUIElementCreateApplication` up to 30×/s in the title-bar hover path (pid-keyed cache).
  - **Zombie-poll fix**: `MissionControlHoverService.deinit` now invalidates `windowFetchTimer` — a dealloc without `stop()` previously kept polling windows every 0.5 s forever.
  - **Smaller detection scan**: Mission Control window-list copy now uses `.excludeDesktopElements`.
- **Performance Regression Tests**: New `Tests/PerformanceTests.swift` — 9 wall-clock budget tests guarding the frame gate (30 Hz cap, concurrency safety, throughput), keystroke pre-filter (correctness + 100k-call budget), MC detection cache short-circuit, and window-list fuzzy-match/sort throughput. Registered in `TestRunner.swift`.
- **Title Bar Gestures & Shortcuts Outside Mission Control**: New opt-in setting that applies all gestures and Cmd-shortcuts while hovering the title bar of the frontmost window in normal desktop mode. Hover detection is a ~28 pt top-strip geometry check plus an `AccessibilityService.isFrontmostWindow(_:)` focused-window check, so only the frontmost window responds. Toggle via Settings → General (`isTitleBarActionsOutsideMCEnabled`, persisted under `mcsc.titleBarActionsOutsideMC.enabled`). Both this and the Dock outside-MC toggle now default to **off**.
- **Lint & Architecture Hardening**: Full SwiftLint + SwiftFormat cleanup (0 warnings) with trailing-comma policies aligned across both tools, CF `unsafeDowncast` after typeid checks, inclusive-language renames, and structural splits to meet size/complexity budgets: `ShortcutViewModel` (+TargetResolution / +Lifecycle / +EventHandlers), `MissionControlHoverService` (+Observers / +InputTap / +KeyboardSearch), one file per settings pane, and decomposed router dispatch switches.

## 0.5.2-beta (22 Aug 2026)

- **Make Smaller (−33%) resize action**: New gesture action that shrinks the window from its center by ~33% (1/1.33 factor, the inverse of Make Larger) clamped to a 200×100 pt minimum and screen bounds. Available as a selectable action in the gesture settings pop-ups (not bound by default), with app-level parity for Dock targets. Flashes a new `.makeSmaller` cursor feedback mode (`arrow.down.right.and.arrow.up.left`, accent palette). Adds `MakeSmallerAction` (`WindowActions/SizeActions.swift:58`) and `MakeSmallerAppAction` (`AppActions.swift:134`).
- **Lint & Style Hardening**: Fixed all SwiftLint / SwiftFormat violations blocking CI (`empty_count`, `identifier_name`, `line_length`, `cyclomatic_complexity`, `function_body_length`). Renamed `CoreDockSendNotification` → `coreDockSendNotification` (`@_silgen_name` preserved), table-drove `ShortcutConfiguration.init`, split `ShortcutActionRouter` into focused helpers. Auto-formatted 54 files.
- **Routing Refactor**: `ShortcutActionRouter` decomposed from 57 → <25 cyclomatic complexity via `routePureCmdShortcut`, `routeShiftTabActions`, `routeShiftWindowSizeActions`, `routeShiftDesktopActions`.
- **Cursor Symbol Fix**: `spaceRight` / `spaceLeft` now correctly use `arrow.right/left.square.fill` (was `arrowshape.*.circle.fill`) to match spec and fix `CursorFeedbackOverlayTests`.

## 0.5.1-beta (21 Aug 2026)

- **Cursor-Flash Symbol Animation Refinements**: Polished every cursor feedback flash:
  - **Close / Force Quit**: added a `.bounce.up.byLayer` entry effect on top of the hover-style scale-up.
  - **Minimize / Hide**: base symbol now morphs from the outline `minus.circle.fill` / `eye.slash.circle.fill` into their filled counterparts via `.replace.downUp.byLayer`.
  - **Eject**: `eject.fill` base morphs into `eject.circle.fill` via `.replace.magic` (fallback: `.downUp.wholeSymbol`).
  - **Tab swipes**: `.wiggle.byLayer` now plays unconditionally (dropped the pre-macOS 26 `.bounce` fallback) and unused `.bounce` / `.appear` cases were removed.
  - **Clipping fix**: reduced the flash scale-up from 1.08× → 1.03× so glyphs no longer clip at the panel bounds.

## 0.5.0-beta (21 Aug 2026)

- **Dock Gestures & Shortcuts Outside Mission Control**: All dock-targeted keyboard shortcuts (`Cmd+W`, `Cmd+Q`, `Cmd+M`, `Cmd+H`) and multitouch gestures (pinch-in, pinch-out, horizontal/vertical swipes, two-finger double-tap) now work directly over Dock icons in normal desktop mode without needing Mission Control open. Fully configurable via `isDockActionsOutsideMCEnabled` and status bar menu toggle (`"Dock Gestures & Shortcuts (outside MC)"`).
- **App Exposé & Context Menu Suppression (`DockInteractionSuppressor`)**: Introduced a dedicated low-level Quartz event tap service that intercepts `smartMagnify` (type 32), `quickLook`, `magnify`, and click events over the Dock when gestures/double-taps are active. This completely prevents macOS App Exposé from inadvertently opening during two-finger double taps while preserving single-click app switching.
- **Direct Dock AX Hit-Testing**: Enhanced `AccessibilityService.getElement(at:)` with a direct `AXUIElement` application hit-test fallback when system-wide hit testing returns `-25200` (`kAXErrorCannotComplete`) over the Dock process.
- **Pinch-Out Gesture for Fullscreen & Windowing**: New `PinchOutRecognizer` (extracted shared `BasePinchRecognizer`) — `pinch-out` toggles fullscreen (`kAXZoomButtonAttribute` + `CoreDockSendNotification("com.apple.expose.awake")`), `Cmd+pinch-out` creates a new window (`Cmd+N`). Includes distinct haptic (`alignment → levelChange` vs `levelChange → levelChange` for pinch-in) and `.fullscreen` cursor feedback (`arrow.down.left.and.arrow.up.right.circle.fill`, black/green palette). Toggle via `isPinchOutEnabled` / menu bar. See `PinchOutRecognizer.swift`, `WindowActions/WindowControlActions.swift:ToggleFullscreenAction`, `HapticService.swift:pinchOut`.
- **Dock Parity for Tiling / Fullscreen**: `SwipeDown` (Fill / Make Larger), `DoubleTap` (Reasonable 60% / Almost 90%), and `Pinch-Out` (Fullscreen) now resolve Dock targets via `AppActions.swift:111` — swiping/resizing on a Dock icon in Mission Control acts on the app's windows. `GestureActionRouter` previously returned `.none` for Dock on those paths.
- **Fullscreen Hover + Event-Tap Resilience**: `PreviewCloseButtonOverlay.Mode.fullscreen` (4th mode, green `arrow.down…circle.fill`) added to hover button; `MissionControlWindowActions.swift:performFullscreen` provides Mission Control dictionary path (`CoreDockSendNotification`) fallback. `EventTapService` auto-recreates tap on `.tapDisabledByTimeout` / `.tapDisabledByUserInput`.
- **Tab-Close Reliability Fix**: `AccessibilityService.findActiveTabCloseButton(in:)` now recursively descends bounded depth 8, skipping `AXWebArea`, to find `AXTabGroup` under `AXGroup` wrappers (Chrome). Fixes `Cmd+W` / swipe-left previously falling back to unreliable `Cmd+W`. Fallback now focuses hovered window via `kAXFocusedAttribute` first.
- **macOS 14+ Symbol-Effect Fallbacks**: Dropped macOS 26-only `.wiggle` / `.magic` requirements — `.wiggle.byLayer` falls back to `.bounce` on <26, `.magic(fallback: .upUp)` falls back to `.upUp.byLayer`. Prevents missing animations on 14/15.
- **MVVM Reorganization**: Moved to strict MVVM layout — `Models/Actions/`, `Models/Gestures/`, `Services/{Accessibility,EventTap,Haptics,LaunchAtLogin,MissionControl,Multitouch}`, `ViewModels/Routing/`, `Utilities/`. Extracted `ShortcutActionRouter` / `GestureActionRouter` / `ActionRegistry` / `ShortcutConfiguration` and `ScreenGeometry` / `SymbolImageFactory` / `KeyboardEventPoster`.
- **README Feature Advertising**: Expanded `README.md:34` from 7 to 11 bullets — new standalone entries for Hover Buttons, Cursor Feedback + Haptics (14 modes), Window Tiling & Tab Control, Auto-Eject, Dock-Aware Targeting, and Fully Configurable toggles.
- **Includes 0.4.1 & 0.4.2**: This beta rolls up **Mounted Volume Auto-Eject (0.4.1)** and **Type-to-Select Fuzzy Finder (0.4.2)** — see entries below — which were committed after `v0.4.0-beta` but not yet released.

## 0.4.2 (20 Aug 2026)

- **Type-to-Select Window Fuzzy Finder**: Simply start typing any app or window name while in Mission Control to immediately search, rank, and highlight visible windows:
  - **Stateless Selection Engine (`WindowSelectionEngine`)**: Ranks matches with prefix hits taking priority over substring hits, sorted alphabetically and by window ID.
  - **Top-Left Shoulder Targeting**: Targets the thumbnail's top-left shoulder (inset 20 pt right & down) rather than the center, ensuring windows grouped/stacked by application remain reachable without being blocked by the close/minimize button bar.
  - **Native Highlight Synchronization**: Injects synthetic `.mouseMoved` events so macOS Mission Control paints its native blue highlight on the matched window while keeping `hoveredWindow` in sync for subsequent `Cmd` shortcuts (`Cmd+W`, `Cmd+Q`, `Cmd+M`).
  - **Activation with 50 ms Dwell Click (`WindowActivationAction`)**: Pressing `Enter` / `Return` injects a timed `mouseMoved` → `leftMouseDown` → 50 ms dwell → `leftMouseUp` sequence at `.cghidEventTap` to reliably activate and raise the window while dismissing Mission Control.
  - **Dedicated HID Key Tap (`MCKeyboardTapService`)**: Installs a `.cghidEventTap` `keyDown` tap active strictly during Mission Control to capture keystrokes before the WindowServer swallows them.
  - **Dock-Style Query Pill (`SearchBarOverlay`)**: Renders an uppercase, bold (22 pt heavy) query bar using continuous squircle corners (`layer.cornerCurve = .continuous`) and macOS HUD material, floating cleanly above the Dock.
  - **Navigation Controls**: `Tab` and `Down Arrow` cycle forward; `Up Arrow` cycles backward; `Backspace` deletes characters; `Escape` (or 2-second idle timeout) resets the query.
- **Community Acknowledgement**: Special thanks to [OpenMissionControl](https://github.com/nohackjustnoobb/OpenMissionControl) and [PR #3 (changes)](https://github.com/nohackjustnoobb/OpenMissionControl/pull/3/changes) for inspiring and unlocking key techniques in macOS Exposé window handling and low-level SPI usage.

## 0.4.1 (20 Aug 2026)

- **Mounted Volume Auto-Eject Enhancement**: When pressing `Cmd+W` or `Cmd+Q` (or using pinch-in/swipe-left gestures) on a Finder window showing an ejectable volume (e.g. DMG installers) in Mission Control, MCSC automatically closes the window and unmounts/ejects the volume.
- **Eject Feedback Overlay**: Flashes `eject.circle.fill` with Red 100% primary tint (`[.white, .systemRed]` palette) and the same hover-style scale + alpha animation (1.08× scale over 0.15s ease-out) at the cursor position.
- **Menu Bar Toggle**: Added "Auto-Eject Mounted Volumes" toggle to status bar menu.

## 0.4.0-beta (18 Aug 2026)

- **Cmd+W Multi-Window Targeting Fix**: `CloseTabAction`/`CloseTabAppAction` now close the hovered window's active tab reliably in Mission Control. `findActiveTabCloseButton` recursively descends the AX tree (bounded depth, skipping `AXWebArea`) to locate the `AXTabGroup`/`AXRadioButton` close button — fixing browsers whose tab strip is nested under an `AXGroup` (e.g. Chrome) rather than a direct window child, which previously forced the unreliable ⌘W fallback. When no accessible tab button exists, the ⌘W fallback now focuses the hovered window first via `kAXFocusedAttribute` (best-effort). Browsers with non-standard tab UIs (Zen, Dia) or limited AX exposure (Safari) still fall back to the ⌘W path.
- **Tab Swipe Feedback**: two-finger swipe-left (Close Tab) flashes `xmark.rectangle.fill`, swipe-right (Reopen Tab) `plus.rectangle.fill`, Cmd+swipe-left (Close All Tabs) `rectangle.badge.xmark`, and Cmd+swipe-right (New Window) `rectangle.badge.plus` at the cursor — all animated with `.wiggle.byLayer` on macOS 26+ (`.bounce` fallback before). This closes the last cursor-feedback gaps: every shortcut and gesture now flashes.
- **Maximize Feedback**: swipe-down (Make Larger) now flashes an accent-coloured `rectangle.fill` at the cursor, animated with a `.replace.downUp.byLayer` content transition.
- **Hover Button Modifier Actions**: the Mission Control hover button now supports three actions. No modifier shows the Close button; holding **Option** switches it to Minimize (`minus.circle.fill`); holding **Cmd** switches it to Force Quit (the black→purple `xmark.circle.fill`). Clicking performs the shown action. Cmd takes precedence when both modifiers are held.
- **Resize Feedback**: two-finger double-tap (Reasonable Size), Cmd+two-finger double-tap (Almost Maximize), and swipe-down (Maximize) now flash accent-tinted symbols at the cursor — `inset.filled.center.rectangle` for Reasonable, `inset.filled.rectangle` for Almost, and `rectangle.fill` for Maximize — all sharing the same accent colour and `.replace.downUp.byLayer` content transition.
- **Extensible Replace Transitions**: `CursorFeedbackOverlay.Mode` gained a second animation descriptor — `replaceTransition` — so a feedback type can choose a `setSymbolImage` content transition (symbol morphs from the previous symbol) instead of an in-place `addSymbolEffect`. New replacement styles are one `case` plus one line in `show()`.
- **Hide Feedback**: `Cmd+H` and Cmd+swipe-up (hide) now flash a distinct `smallcircle.filled.circle.fill` at the cursor, tinted with a Primary / Accent / None palette (black / system blue / clear) and a `.bounce` entry animation.
- **Extensible Feedback Modes**: `CursorFeedbackOverlay.Mode` is now data-driven — each mode declares its SF Symbol name, accessibility label, tint palette, and optional entry symbol effect. Adding a new feedback type is a single `case` plus four descriptor lines; the image factory, caching, and animation plumbing are shared.
- **Force-Quit Feedback**: `Cmd+Q` and Cmd+pinch-in (force quit) now flash a distinct `xmark.circle.fill` at the cursor, rendered with a Black → Purple gradient variable palette and a hover-style scale-up + fade-in (1.08×, 0.15 s ease-out) entry animation matching the close button's hover, so quit actions read differently from close (red X) and minimize (black/yellow minus) through their palette.

## 0.3.2 (17 Aug 2026)

- **Cursor-Anchored Action Feedback**: Reused the same `xmark.circle.fill` (Close) and `minus.circle.fill` (Minimize) symbols from the Mission Control hover overlay as a transient, non-interactive visual feedback flash anchored at the mouse cursor whenever a close or minimize action executes:
  - `Cmd+W` (close) → red X flash at the cursor.
  - `Cmd+M` (minimize) → yellow minus flash at the cursor.
  - Pinch-in (close) and swipe-up (minimize) gestures → matching feedback at the cursor.
  - Auto-fades after ~0.6 s; repeated triggers reset the timer. Click-through (`ignoresMouseEvents`), lazily allocated, and cleaned up on `stop()`.
  - Close and force-quit feedback share a hover-style scale-up + fade-in (1.08×, 0.15 s ease-out) entry animation matching `CloseButtonView.setHovered`.
- **Feedback Timing Fix**: Feedback now emits *before* the (blocking, synchronous) Accessibility action instead of after it, so the symbol and haptic land at the same moment the close/minimize shortcut or gesture fires — rather than once the window has already closed or minimized (which read as janky, out-of-sync feedback).
  - The overlay sets its opacity synchronously (plus a `CATransaction.flush()`) and actions are deferred one run-loop turn, ensuring the symbol is composited on screen *before* the blocking AX action starves the main run loop — otherwise it would only render as the action completes and immediately fade (a flicker).
- **Animated Retract**: the symbol exits with a `.disappear.byLayer` symbol effect (each symbol layer vanishes sequentially) and a concurrent panel fade instead of a plain fade. Available on macOS 14+. The retract leads the display window by ~0.12 s so the exit overlaps, rather than waiting for, the end of the flash.

## 0.3.1 (17 Aug 2026)

- **Mission Control Hover Buttons**: Added preview close (`xmark.circle.fill`) and minimize (`minus.circle.fill`) action overlay button anchored directly to the top-left vertex of window thumbnails in Mission Control.
  - Supports Cmd-hold toggle to switch between Close and Minimize modes with smooth symbol content replacement animations.
  - Integrated an `.appear.byLayer` entry symbol animation.
- **Bug Fix**: Fixed application crash when clicking the close or minimize overlay button caused by recursive `dispatch_sync` execution on the main queue within the event tap callback.
- **Reliability & Fallbacks**: Added type-safe AX attribute resolution, fallback application activation + action triggering for non-standard windows, and window list caching cleanups.

## Archived (pre-0.3.1)

Older incremental changes from early July–mid August 2026 (haptics, gesture target validation, Dock AX fixes, MVVM reorg, etc.) are archived in git history. See `git log --oneline --before="2026-08-17"` for details.
