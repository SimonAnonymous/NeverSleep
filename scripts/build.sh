#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
flags=(-c release)
if [[ ${1:-} == --universal ]]; then
    flags+=(--arch arm64 --arch x86_64)
fi
swift build "${flags[@]}"
bin="$(swift build "${flags[@]}" --show-bin-path)"
mkdir -p .build dist
stage="$(mktemp -d .build/bundle.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
app="$stage/NeverSleep.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources" "$stage/AppIcon.iconset"
cp Resources/Info.plist "$app/Contents/"
cp LICENSE "$app/Contents/Resources/LICENSE.txt"
cp "$bin/NeverSleep" "$bin/LidGuard" "$app/Contents/MacOS/"
swift scripts/icon.swift "$stage/AppIcon.iconset"
iconutil -c icns "$stage/AppIcon.iconset" -o "$app/Contents/Resources/AppIcon.icns"
plutil -lint "$app/Contents/Info.plist"
for exe in "$app"/Contents/MacOS/*; do
    strip -S -x "$exe"
    if [[ ${1:-} == --universal ]]; then
        arches=" $(lipo -archs "$exe") "
        [[ $arches == *" arm64 "* && $arches == *" x86_64 "* ]]
    fi
done
codesign -s - --force --identifier io.github.SimonAnonymous.NeverSleep.LidGuard "$app/Contents/MacOS/LidGuard"
codesign -s - --force "$app"
codesign --verify --strict --deep --verbose=2 "$app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
archive="NeverSleep-$version.zip"
ditto -c -k --norsrc --keepParent "$app" "$stage/$archive"
rm -rf dist/NeverSleep.app
mv "$app" "$stage/$archive" dist/
(cd dist && shasum -a 256 "$archive" > "$archive.sha256")
echo "已构建 dist/NeverSleep.app 和 dist/$archive"
