# Busted

[简体中文](README.zh-CN.md)

Busted is a native macOS menu-bar app that shows what changed in your local agent skills. It watches `SKILL.md` directories, groups symlinked copies into a single skill, and lets you inspect file-by-file diffs without leaving the app.

**Requires macOS 26.0 or later on Apple Silicon.** The app interface is currently in Simplified Chinese.

![Busted’s menu-bar activity feed showing a newly added demo skill](docs/screenshots/activity-feed.png)

## What it does

- **Watch skills from one place.** Busted discovers common shared and agent-specific skill directories, including those for Claude Code, Codex, Gemini, and Trae. You can also add a project directory. Symlinks to the same skill are grouped, and broken mounts are flagged.
- **Review what changed.** Search the activity feed by skill name, path, or file. Open a record to inspect a line-by-line diff, copy it, or reveal the skill in Finder. Busted compares local snapshots and can summarize changes that happened while it was closed or the Mac was asleep.
- **Undo a recorded change.** Right-click an activity row, or use its `…` menu. Move a newly added skill to Trash when it is unchanged and not shared with another configured source, or restore the files affected by a modification. Busted previews the affected paths and rechecks them before writing. Newer edits and missing snapshots block the operation.
- **Control notifications.** Pause notifications without losing change history, or pause monitoring entirely. If you stop monitoring, Busted establishes a new baseline when you resume instead of replaying intervening changes.

![Busted’s file-by-file diff window for a demo SKILL.md; the home directory is abbreviated](docs/screenshots/change-diff.png)

[View the settings screenshot](docs/screenshots/settings.png).

## Download

Download the Apple Silicon DMG from [GitHub Releases](https://github.com/seedotlee/busted/releases/latest). The DMG is ad hoc signed and not notarized. Gatekeeper may block a downloaded copy; if it does, build locally from the source below rather than disabling system protections.

## Build and run

Install Xcode with the macOS 26 SDK (or newer) and Swift 6.2 or later. From the repository root:

```bash
swift test
```

```bash
./scripts/package.sh
```

The script creates `dist/Busted.app` and `dist/Busted-<version>-arm64.dmg`. Open the local DMG, drag Busted into Applications, then launch it. Look for the outlined B icon in the menu bar; Busted does not appear in the Dock. On first launch it asks for notification permission. You can decline and still use the activity feed and diffs.

```bash
./scripts/verify-package.sh
```

On a Mac with a desktop session, the optional smoke test launches the packaged app against isolated fixture data. It does not read your installed skills or change your Busted settings.

```bash
./scripts/smoke-test.sh
```

Local builds are **ad hoc signed** by default and are not notarized. A DMG transferred to another Mac may be blocked by Gatekeeper. `BUSTED_SIGN_IDENTITY` can select a local signing identity for the app; the script does not run Apple notarization.

## Local data

Busted does not execute skill scripts or send data over the network. Monitoring is read-only unless you confirm a Trash or restore action. Change snapshots are stored in `~/Library/Application Support/Busted/history.sqlite`. Supported UTF-8 text files up to 512 KiB can be diffed; larger or non-text files are tracked by metadata and SHA-256. By default, Busted keeps at most 200 records and deletes records older than 30 days. To delete the saved events and diffs, choose **Clear History…** at the bottom of the activity feed and confirm. This leaves your skill files and the current baseline untouched.

Snapshots may contain private file contents. Diagnostic exports omit snapshots and diffs but can include local paths and directory names.
