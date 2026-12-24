# Diff Window Focus Implementation Plan

**Goal:** Guarantee the Diff window gets immediate, unobstructed keyboard focus at `.normal` window level without ever being covered by the menu-bar popover.

**Architecture:** `AppDelegate` immediately dismisses the `NSPopover` when opening Diff (`showDetail`) or when clicking inside Diff (`dismissPopoverIfOutside`), centers new windows on the popover's display, activates the accessory app reliably, and keeps Diff permanently at `.normal` window level.

**Tech Stack:** AppKit, SwiftUI, SwiftPM.

**Spec:** `docs/superpowers/specs/2026-12-21-diff-window-focus-design.md`

## Implementation

- [x] Dismiss `NSPopover` immediately (without lingering close animation) in `showDetail`, `showPreferences`, `togglePopover`, and `dismissPopoverIfOutside` (including clicks inside Diff).
- [x] Activate the menu-bar accessory app reliably in `show(_:)`, deminiaturize if minimized, keep Diff at `.normal` level, and center newly created windows on the popover's display.
- [x] Update the native smoke scenario in `BustedApp.swift` to verify popover dismissal on opening/clicking Diff, unobstructed `.normal`-level Diff focus, `Command-W`, outside-click dismissal, and inline panel actions.
- [x] Run `swift test`, `git diff --check`, package build/verification, isolated native smoke test, and restart `dist/Busted.app`.
