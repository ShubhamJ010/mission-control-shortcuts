<div align="center">

<img src="./docs/assets/icon.png" width="96" alt="MCSC app icon">

# MCSC: Mission Control Shortcuts

### Keyboard shortcuts and trackpad gestures for Mission Control

[![Platform](https://img.shields.io/badge/platform-macOS%2027-000000)](https://www.apple.com/macos/)
[![SDK](https://img.shields.io/badge/SDK-macOS%2027-007AFF)](https://developer.apple.com/macos/)
[![Language](https://img.shields.io/badge/language-Swift-FA7343)](https://swift.org)
[![License](https://img.shields.io/badge/license-MIT-blue)](https://opensource.org/licenses/MIT)

A free, open-source menu bar app that turns Mission Control previews into
windows you can act on. Migrated and developed for **macOS 27**, type to find one,
swipe or press to close, minimize, tile, quit, or eject it.

[Features](#features) · [Installation](#installation) · [Building from Source](#building-from-source) · [Usage](#usage) · [Documentation](#documentation) · [Contributing](#contributing)

<img src="./docs/assets/preview.gif" alt="MCSC in action: type-to-select and window actions inside Mission Control" width="800">

</div>

---

Mission Control already shows you every open window. MCSC makes those previews
actionable: point at one, type its app name, or flick two fingers, and the
window closes, minimizes, tiles, quits, or ejects its disk image.

It listens only while Mission Control is open. On the desktop, in Launchpad,
and inside Finder folder stacks it stays completely silent, so your normal
shortcuts never change. A keystroke pre-filter ensures typing in other apps
costs MCSC zero Accessibility IPC. Everything runs event-driven in a
single AppKit process that idles around 12 MB of RAM with 0% CPU (migrated and
measured on macOS 27 with Mission Control open and closed; see
[PERFORMANCE.md](./docs/PERFORMANCE.md)).

## Features

- **Type to find any window**: Start typing an app name inside Mission Control. Fuzzy matching ranks open windows instantly, marks the best match with a native highlight, and displays a Dock-style query pill. `Tab` cycles matches, and `Enter` focuses the window.
- **14 trackpad gestures**: Pinch to close or force quit, swipe up to fill the screen, swipe down to minimize, and double-tap to resize. Each gesture includes a `Cmd` modifier variant for fourteen distinct actions under two fingers. Gestures fire once per finger lift to avoid accidental repeats.
- **Tile and resize directly**: Fill the screen, expand by 33%, snap to 60%, or almost maximize to 90%, plus a reversible Make Smaller action that returns windows to their original size.
- **Eject disk images from the overview**: Hover over a Finder window showing a mounted DMG, pinch in or press `Cmd+W`, and MCSC closes the window and unmounts the volume. No manual trip to the Finder sidebar.
- **Feedback you can feel**: Every action flashes its corresponding SF Symbol at the cursor paired with a tactile click, confirming the action immediately.
- **The Dock answers too**: Hover over Dock icons on the desktop to trigger app-level shortcuts and gestures. Point at a window preview for window actions, or point at the Dock for app actions. App Exposé stays suppressed mid-gesture.
- **Strictly scoped**: Nothing is intercepted outside Mission Control.
- **PiP stays out of the way**: Browser picture-in-picture windows and always-on-top panels are never treated as document windows, so gestures skip them by default. Opt an app back in with one `defaults` key.
- **Configurable**: Toggle individual shortcuts and gestures from the menu bar, or enable launch at login.

## Installation

> [!NOTE]
> MCSC is migrated and developed specifically for **macOS 27** (macOS 27 SDK). macOS 27.0 or later is required.

MCSC needs the Accessibility permission to inspect windows and intercept
input while Mission Control is open:

```text
System Settings → Privacy & Security → Accessibility
```

The first launch prompts for it, and the app starts as soon as permission is granted.
Without it, MCSC runs but cannot act on windows.

### Homebrew (Recommended)

```bash
brew tap ShubhamJ010/tap
brew trust ShubhamJ010/tap # on Homebrew 6+
brew install --cask mcsc
```

*The cask automatically strips quarantine attributes during install.*

### Downloaded release builds

Release binaries are unsigned, so macOS blocks them on first open. Clear the
quarantine flag with:

```bash
xattr -cr /Applications/MCSC.app
```

(Adjust the path if you keep the app elsewhere.)

To sign a distributed build yourself:

```bash
sentinel sign --app MCSC.app --identity "Developer ID Application: Your Name (TeamID)"
codesign -dv --verbose=4 MCSC.app
```

### Building from Source

**Requirements:**
- macOS 27.0 or later
- Xcode 27+ with the macOS 27 SDK

You can build and run MCSC either via the command line with `make` or via Xcode.

#### Option A: Command Line with Makefile (Recommended)

```bash
git clone https://github.com/ShubhamJ010/mission-control-shortcuts.git
cd mission-control-shortcuts

# Build, install to /Applications, and launch
make run
```

Other available tasks:
```bash
make build       # Compile Release configuration without installing
make install     # Build and install to /Applications/MCSC.app
make stop        # Terminate running MCSC instance
make clean       # Remove build artifacts and derived data
make help        # View all available make targets
```

**Signing and Accessibility:** macOS ties the Accessibility grant to the app's
code signature. Ad-hoc signing changes it on every build, so each rebuild forces
a re-grant. Run this once to create a stable local identity named `MCSC-Dev`,
which `make` then picks up automatically:

```bash
make signing-identity
```

If you sign with your own Apple Development certificate instead, pass it
explicitly: `make install CODE_SIGN_IDENTITY="Apple Development: ..."`.

#### Option B: Xcode

```bash
git clone https://github.com/ShubhamJ010/mission-control-shortcuts.git
cd mission-control-shortcuts
open MCSC.xcodeproj
```
Select the **MCSC** scheme and press `Cmd+R` to build and run.

## Usage

MCSC lives in the menu bar with no Dock icon. Use its menu to toggle individual
shortcuts and gestures, enable launch at login, or quit.

Once Mission Control is open, point at any preview or just start typing.

### Type-to-select

| Input | Action |
| --- | --- |
| Type letters / numbers | Fuzzy-match window owner names, highlight best match |
| `Enter` | Activate selected window, dismiss Mission Control |
| `Tab` / `Down` | Cycle forward through matches |
| `Up` | Cycle backward through matches |
| `Esc` / `Backspace` | Clear query / delete last character |

### Keyboard shortcuts

| Shortcut | Action |
| --- | --- |
| `Cmd + W` | Close window or tab (mounted volume → close + eject) |
| `Cmd + Q` | Force quit app (mounted volume → close + eject) |
| `Cmd + M` | Minimize window |
| `Cmd + H` | Hide app |
| `Cmd + Space` | Recover a stuck Mission Control / Spotlight state |

### Trackpad gestures

| Gesture | Action | With `Cmd` |
| --- | --- | --- |
| Pinch in | Close window / quit app | Force quit app |
| Swipe left | Close active tab | Close window |
| Swipe right | Reopen closed tab | New window |
| Swipe up | Fill screen | Make larger (+33%) |
| Swipe down | Minimize window | Hide app |
| Double tap | Reasonable size (60%) | Almost maximize (90%) |

On windows showing an ejectable volume, pinch-in and swipe-left eject instead
of closing. Hover buttons on each preview offer Close, Minimize (`Option`), and
Force Quit (`Command`) without touching the keyboard.

### Floating windows (PiP)

Browser picture-in-picture windows and always-on-top panels have no title bar,
so MCSC never treats them as targets. This is on by default; configure it from
Terminal (changes apply live):

```sh
# master toggle — delete the key to restore the default (ignored)
defaults write sj010.MCSC mcsc.windowComponents.ignoreFloating -bool false
defaults delete sj010.MCSC mcsc.windowComponents.ignoreFloating

# treat one app's floating windows like normal windows again
defaults write sj010.MCSC "mcsc.windowComponents.allow.app.zen-browser.zen" -bool true
defaults delete sj010.MCSC "mcsc.windowComponents.allow.app.zen-browser.zen"
```

### Dock autohide workaround (optional)

MCSC auto-recovers the macOS Dock autohide latch without restarting Dock or
changing your preferences (requires one-time Automation permission for System
Events). If you still see post-wake Dock lockups, you can optionally speed up
Dock autohide yourself from Terminal:

```sh
# apply (removes autohide delay and shortens animation)
defaults write com.apple.dock autohide-delay -float 0 && defaults write com.apple.dock autohide-time-modifier -float 0.25 && killall Dock

# undo (restore macOS defaults)
defaults delete com.apple.dock autohide-delay; defaults delete com.apple.dock autohide-time-modifier; killall Dock
```

## Documentation

- [SHORTCUTS.md](./docs/SHORTCUTS.md) - Every shortcut, fuzzy finding details, and hover buttons.
- [GESTURES.md](./docs/GESTURES.md) - Every gesture and how recognition works.
- [MISSION_CONTROL.md](./docs/MISSION_CONTROL.md) - How MCSC detects and scopes to Mission Control.
- [MOVE_WINDOW_TO_DESKTOP.md](./docs/MOVE_WINDOW_TO_DESKTOP.md) - Moving windows across Spaces.
- [SYMBOLS.md](./docs/SYMBOLS.md) - The SF Symbol map behind feedback overlays.
- [PERFORMANCE.md](./docs/PERFORMANCE.md) - The memory and CPU budget, profiling recipes, and measured numbers.
- [ARCHITECTURE.md](./docs/ARCHITECTURE.md) - MVVM design, event taps, and low-level choices.
## Contributing

Contributions are welcome! Please read [CONTRIBUTING.md](./CONTRIBUTING.md) for architectural constraints, developer standards, and the PR checklist.

- **Strict Memory Budget:** All changes must keep memory footprint **under 13 MB** (baseline ~12.4 MB).
- **No Tests:** Per project architecture rules, this repository maintains zero automated test files.
- **Persistent Accessibility Permissions:** Read [CONTRIBUTING.md](./CONTRIBUTING.md#3-persistent-accessibility-permissions) to configure a local `MCSC-Dev` certificate and avoid re-authorizing Accessibility on every rebuild.

## Credits

- Inspired by [Mission Control Plus](https://www.folivora.ai/missionscontrol)
  and [Swish](https://highlyopinionated.co/swish/), whose gesture model MCSC
  follows within Mission Control.
- Special thanks to
  [OpenMissionControl PR #3](https://github.com/nohackjustnoobb/OpenMissionControl/pull/3/changes)
  by `nohackjustnoobb`. Studying that implementation unlocked private Exposé
  SPIs (`CoreDockSendNotification`) and Quartz event routing inside Mission
  Control after I had been stuck on both for weeks.
- Built with AI coding tools as a learning project. If you want a polished,
  production-grade experience, support the original developers above.

Licensed under the MIT License.
