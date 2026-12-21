# Busted Change Actions Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Allow confirmed, guarded removal of an added Skill and reversal of a modification from change history.

**Architecture:** BustedCore validates history against live files and generates a confirmation preview. The monitor serializes operations with scans, and the native feed menus use the same confirmation flow for both entry points.

**Tech Stack:** Swift, Darwin, Foundation, CryptoKit, AppKit and SwiftUI.

**Spec:** `docs/superpowers/specs/2026-12-21-change-actions-design.md`

## Global Constraints

- Only explicit, confirmed actions write monitored files. Never execute Skill content or erase its history.
- macOS 26+ on arm64; no new dependencies or database migration that invalidates old history.
- Do not operate on a live user Skill during verification. No commit unless separately requested.

## Review Focus

- Shared and external links cannot silently become dangling due to removal.
- An added Skill with new untracked/ignored content is not sent to Trash.
- An edit after confirmation preview, or a symlink replacing an intermediate directory, cannot be overridden.
- A non-text or otherwise unavailable snapshot blocks the whole record before writes.
- Changes from the action are recorded by normal reconciliation, without erasing the source event.

---

### Task 1: Guarded actions

**Files:** `Sources/BustedCore/{ChangeAction,Models,Scanner,MonitorService}.swift`, `Tests/BustedCoreTests/ChangeActionTests.swift`.

**Interfaces:** `ChangeAction.forChange(_:) -> ChangeAction?`, `ChangeActionExecutor.preview(_:sources:) throws -> ChangeActionPreview`, `ChangeActionExecutor.perform(_:sources:) throws`, queued preview/perform on `MonitorService` delivering results on its existing delivery queue.

- [ ] Add tests that validate approved add/remove and core/files restoration, reject newer edits and ignored content, shared mounts, symlink components and unavailable snapshots, and verify history reconciles after an action. Run `swift test --filter ChangeActionTests` and observe missing implementation failure.
- [ ] Implement exact content comparison, path-safe traversal, live mount discovery, system Trash, restorative writes that preserve safe file permissions, and best-effort rollback if multiple writes fail. Add optional file mode to new snapshots without invalidating old events. Serialize actions with scans and reconcile via existing SQLite flow.
- [ ] Run `swift test --filter ChangeActionTests` and verify all cases pass.

### Task 2: Native surface and deliverable

**Files:** `Sources/Busted/{AppModel,PopoverView,BustedApp}.swift`, `README.md`.

- [ ] Extend app smoke test to verify both confirmed core actions using fixture paths and a fixture-only Trash destination. Verify the smoke test detects missing action wiring.
- [ ] Add action items to the existing shared menu, display preview in a native confirmation dialog and report errors without writing. Use the same queued service for preview and execution; don't bypass when notification is muted, but block completely paused monitoring.
- [ ] Run `swift test`, rebuild Apple Silicon DMG, verify its signature/mount and run app smoke against an isolated fixture, without stopping the user's live app.
