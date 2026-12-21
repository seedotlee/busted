#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"
[[ $(uname -sm) == 'Darwin arm64' ]] || { printf 'Build Busted on an Apple Silicon Mac.\n' >&2; exit 1; }
swift build -c release --arch arm64 --product Busted
bin=$(swift build -c release --arch arm64 --show-bin-path)/Busted
[[ $(/usr/bin/lipo -archs "$bin") == arm64 ]]
mkdir -p dist
stage=$(mktemp -d "$repo/dist/.stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/image/Busted.app"
mkdir -p "$app/Contents/MacOS"
/usr/bin/install -m 755 "$bin" "$app/Contents/MacOS/Busted"
/usr/bin/install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign "${BUSTED_SIGN_IDENTITY:--}" --options runtime "$app"
/usr/bin/codesign --verify --strict "$app"
ln -s /Applications "$stage/image/Applications"
/usr/bin/hdiutil create -fs HFS+ -format UDZO -volname Busted -srcfolder "$stage/image" "$stage/Busted-1.0.0-arm64.dmg"
[[ ! -d dist/Busted.app || -f dist/Busted.app/Contents/MacOS/Busted ]] || { printf 'Refusing to replace an unexpected app bundle.\n' >&2; exit 1; }
/usr/bin/ditto "$app" "$stage/Busted.app"
if [[ -e dist/Busted.app ]]; then mv dist/Busted.app "$stage/previous.app"; fi
mv "$stage/Busted.app" "$repo/dist/Busted.app"
mv -f "$stage/Busted-1.0.0-arm64.dmg" "$repo/dist/Busted-1.0.0-arm64.dmg"
printf '\nBuilt dist/Busted.app and dist/Busted-1.0.0-arm64.dmg\n'
