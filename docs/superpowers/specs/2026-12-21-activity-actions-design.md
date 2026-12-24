# Busted activity actions

Keep people in the activity panel while clearing history, removing a Skill, or restoring files. Add a confirmed “清空历史…” shortcut in the activity footer; it deletes saved events and Diff data but does not change the scan baseline or any Skill files. Keep the existing Settings entry.

A row action shows its preview and confirmation in the panel. Cancel is safe; confirmation is required before any file operation. Show work in progress, then the result, without closing the panel or changing search/filter state. If the panel has already been dismissed, do not reopen it. Keep normal click-outside behavior.

After a file action, reconcile the affected Skill against the filesystem before reporting completion, retaining the original record. Continue honoring previously queued changes and full-scan fallbacks when required. Do not fake history or shorten the debounce for normal external edits.

## Approaches

- **Approved:** Inline confirmation and progress, followed by immediate path-scoped reconciliation. This retains the activity context and avoids reading unrelated Skill contents on the common path.
- Keeping a separate confirmation window and full scan would retain the focus transition and potentially long wait. Optimistically inserting a row would risk showing changes that were not persisted.

Target macOS 26+ on Apple Silicon. Keep the existing filesystem safety checks and notification policy, with no new dependencies.
