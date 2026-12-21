#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
app="$repo/dist/Busted.app"
dmg="$repo/dist/Busted-1.0.0-arm64.dmg"
binary="$app/Contents/MacOS/Busted"
plist="$app/Contents/Info.plist"
[[ -x "$binary" && -f "$dmg" ]] || { printf 'Busted app or DMG is missing\n' >&2; exit 1; }
/usr/bin/plutil -lint "$plist"
[[ $(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$plist") == 26.0 ]]
[[ $(/usr/libexec/PlistBuddy -c 'Print :LSUIElement' "$plist") == true ]]
[[ $(/usr/bin/lipo -archs "$binary") == arm64 ]]
xcrun vtool -show-build "$binary" | grep -Eq '^[[:space:]]*minos[[:space:]]+26\.0(\.0)?[[:space:]]*$'
/usr/bin/codesign --verify --strict "$app"
/usr/bin/hdiutil verify "$dmg"
mount=$(mktemp -d "${TMPDIR:-/tmp}/busted-mount.XXXXXXXX")
mounted=0
cleanup() {
    if ((mounted)); then /usr/bin/hdiutil detach "$mount" >/dev/null; fi
    rmdir "$mount"
}
trap cleanup EXIT
/usr/bin/hdiutil attach -readonly -nobrowse -mountpoint "$mount" "$dmg" >/dev/null
mounted=1
[[ -x "$mount/Busted.app/Contents/MacOS/Busted" && $(readlink "$mount/Applications") == /Applications ]]
/usr/bin/codesign --verify --strict "$mount/Busted.app"
printf 'PASS: arm64-only, macOS 26.0, signed menu-bar app, mountable DMG\n'
