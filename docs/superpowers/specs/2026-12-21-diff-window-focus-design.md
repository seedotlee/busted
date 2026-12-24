# Diff window focus

Opening a change from the menu-bar panel brings the Diff to keyboard focus and keeps the panel open. If the windows would overlap, place the Diff adjacent to the panel where its full current size fits in the same display's visible area. Preserve the size and normal window level; do not pin the Diff above other apps or reposition it on a simple click. If there is no room, permit overlap rather than clipping or shrinking the Diff.

Treat both the menu-bar panel and its Diff window as inside for outside-click dismissal. A click on other windows still dismisses the panel. The status item can still explicitly toggle the panel, and Command-W on the Diff closes only the Diff.

## Approaches

Keep ordinary macOS window levels and avoid overlap through placement where possible. Making the Diff artificially float would let it obscure the panel and change how it behaves in other apps.