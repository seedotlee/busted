# Diff Window Focus Implementation Plan

> **For agentic workers:** Use current-session execution and the red–green native smoke test below.

**Goal:** Keep the panel visible while opening and interacting with the focused Diff.

**Architecture:** `AppDelegate` continues to own both windows and the mouse monitor. Use the panel's display geometry once when opening a Diff; do not alter window levels.

**Tech Stack:** AppKit, SwiftUI, SwiftPM.

**Spec:** `docs/superpowers/specs/2026-12-21-diff-window-focus-design.md`

## Global Constraints

Target macOS 26+ and arm64. Keep existing changes uncommitted. Test on isolated fixtures.

## Review Focus

Opening a Diff, clicking inside Diff, and closing it with Command-W leave the panel open. A click in an unrelated window still dismisses it. If overlapping windows can fit side by side without changing size, they should be placed apart.

## Implementation

- [x] Extend the native smoke scenario in `BustedApp.swift` to check the two-window click behavior and move an overlapping Diff, when space allows. Prove the test fails against the current implementation.
- [x] Keep clicks in the Diff in `dismissPopoverIfOutside(_:)`. Before showing a Diff, move it to a fitting adjacent frame if it overlaps the panel. Do not move an already non-overlapping window.
- [x] Run `swift test`, `git diff --check`, package verification, and the isolated native smoke test. Do not commit, push, or restart the live app without a separate request.