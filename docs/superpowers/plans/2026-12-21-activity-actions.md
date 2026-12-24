# Busted Activity Actions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans for current-session work. Follow the red–green checks below.

**Goal:** Make history clearing discoverable and keep users informed through Skill file actions without leaving the activity panel.

**Architecture:** Drive inline confirmation and progress through `AppModel`. Keep the monitor queue as the only writer of the baseline and activity; reconcile action paths immediately without expanding to a full scan on redundant watch-path changes.

**Tech Stack:** SwiftUI, AppKit, FSEvents, SQLite, SwiftPM.

**Spec:** `docs/superpowers/specs/2026-12-21-activity-actions-design.md`

## Global Constraints

macOS 26+, Apple Silicon, no new dependencies. Do not alter real user fixtures or publish a build.

## Review Focus

Cancelled or dismissed confirmations must never write. Keep click-outside dismissal. A removal must not need a second scan before the activity row appears. Clearing preserves the baseline. Genuine watcher failures or changes must retain full-scan fallback.

### Task 1: Reconcile the action path before completion

- [x] Add a `MonitoringTests.swift` integration test: when trashing the added Skill also changes an unrelated fixture file, the first update records removal without rehashing the unrelated file; a subsequent manual scan detects that edit.
- [x] Run the focused test and observe the unrelated file changing during the current full scan.
- [x] In `MonitorService.swift`, immediately scan pending paths plus the action path for an attempted action. In `FSEventMonitor.swift`, expose actual stream roots so the service does not run a catch-up scan when the removed path was already covered by a parent stream.
- [x] Re-run the focused test and the complete core suite.

### Task 2: Confirm actions and clear history in the panel

- [x] Extend native smoke coverage to request removal through `AppModel` while the popover is visible, cancel once, confirm once, and clear history only after separate confirmation. Check that history and inventory are synchronized, and that the persisted baseline is unchanged after clearing.
- [x] Verify the old modal path fails the smoke scenario. Add inline confirmation and action progress/status in `PopoverView.swift` and `AppModel.swift`; cancel only unconfirmed requests on popover close. Use the existing persisted clear path with a completion signal.
- [x] Run `swift test`, `./scripts/package.sh`, `./scripts/verify-package.sh`, `./scripts/smoke-test.sh`, and `git diff --check`. Leave the changes uncommitted and unpublished.

### Review fixes

- Report an incomplete rescan separately from a completed file operation. Verify with an unreadable sibling file in the restored Skill.
- Retry failed reconciliation without relying on new FSEvents. Verify with a transient SQLite writer lock.
- Clear history in a single SQLite statement; freed database pages can be reused. Compaction cannot cause a completed deletion to report failure.
- Defer the pre-existing race where scan results keep moving to newly watched roots during catch-up; this change retains catch-up whenever the initial scan actually replaces the stream.
