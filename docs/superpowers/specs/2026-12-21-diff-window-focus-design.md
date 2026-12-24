# Diff window focus

Opening a change from the menu-bar panel immediately dismisses the popover, activates Busted, and brings the Diff window forward at the standard `.normal` window level with keyboard focus—matching the Settings window behavior. When creating a new Diff (or Settings) window, center it on the display where the popover was opened.

If the menu-bar panel is reopened while Diff is already visible, clicking inside Diff (or outside the panel) immediately dismisses the popover and focuses Diff. Inline actions inside the panel (remove Skill, restore files, clear history, search, filters) continue to keep the panel open until dismissed. The status item toggles the panel, and Command-W on Diff closes only Diff.

## Approaches

An `NSPopover` anchored to `NSStatusItem` is attached as a child window of `NSStatusBarWindow` at `.statusBar` (level 25), which inherently floats over `.normal` (level 0) document windows. Dismissing the popover immediately (`animates = false` during close to avoid lingering fade-out occlusion on macOS 26/27) and keeping Diff at `.normal` level avoids all window-level hacks, cramped side-by-side resizing, and z-order occlusion during drag/resize/reactivation.
