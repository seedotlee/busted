#!/bin/bash
set -euo pipefail
repo=$(cd "$(dirname "$0")/.." && pwd)
cd "$repo"
[[ $(uname -sm) == 'Darwin arm64' ]] || { printf 'Build Busted on an Apple Silicon Mac.\n' >&2; exit 1; }
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
dmg="Busted-$version-arm64.dmg"
swift build -c release --arch arm64 --product Busted
bin=$(swift build -c release --arch arm64 --show-bin-path)/Busted
[[ $(/usr/bin/lipo -archs "$bin") == arm64 ]]
mkdir -p dist
stage=$(mktemp -d "$repo/dist/.stage.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/image/Busted.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
/usr/bin/install -m 755 "$bin" "$app/Contents/MacOS/Busted"
/usr/bin/install -m 644 Resources/Info.plist "$app/Contents/Info.plist"
# Derive the full macOS icon set from the vector artwork before signing.
iconset="$stage/Busted.iconset"
mkdir "$iconset"
for size in 16 32 128 256 512; do
    /usr/bin/sips -s format png -z "$size" "$size" Resources/Busted.svg --out "$iconset/icon_${size}x${size}.png" >/dev/null
    retina=$((size * 2))
    /usr/bin/sips -s format png -z "$retina" "$retina" Resources/Busted.svg --out "$iconset/icon_${size}x${size}@2x.png" >/dev/null
done
/usr/bin/iconutil -c icns "$iconset" -o "$app/Contents/Resources/Busted.icns"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/codesign --force --sign "${BUSTED_SIGN_IDENTITY:--}" --options runtime "$app"
/usr/bin/codesign --verify --strict "$app"
ln -s /Applications "$stage/image/Applications"
/usr/bin/hdiutil create -fs HFS+ -format UDZO -volname Busted -srcfolder "$stage/image" "$stage/$dmg"
[[ ! -d dist/Busted.app || -f dist/Busted.app/Contents/MacOS/Busted ]] || { printf 'Refusing to replace an unexpected app bundle.\n' >&2; exit 1; }
/usr/bin/ditto "$app" "$stage/Busted.app"
if [[ -e dist/Busted.app ]]; then mv dist/Busted.app "$stage/previous.app"; fi
mv "$stage/Busted.app" "$repo/dist/Busted.app"
mv -f "$stage/$dmg" "$repo/dist/$dmg"
printf '\nBuilt dist/Busted.app and dist/%s\n' "$dmg"
