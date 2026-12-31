#!/bin/bash
# Build only the CLI and its libraries. Never copy or launch the GUI bundle.
set -euo pipefail
cd "$(dirname "$0")/.."
flags=(-c release --product NeverSleepCLI --arch arm64 --arch x86_64)
swift build "${flags[@]}"
bin="$(swift build "${flags[@]}" --show-bin-path)/NeverSleepCLI"
mkdir -p dist
stage="$(mktemp -d .build/cli.XXXXXX)"
trap 'rm -rf "$stage"' EXIT
tool="$stage/neversleep"
cp "$bin" "$tool"
strip -S -x "$tool"
arches=" $(lipo -archs "$tool") "
[[ $arches == *" arm64 "* && $arches == *" x86_64 "* ]]
codesign -s - --force --identifier io.github.SimonAnonymous.NeverSleep.cli "$tool"
codesign --verify --strict "$tool"
if otool -L "$tool" | grep -E 'AppKit.framework|SwiftUI.framework'; then
    echo 'CLI 不应链接界面框架。' >&2
    exit 1
fi
version="$("$tool" --version | awk '{print $NF}')"
[[ "$version" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]]
archive="NeverSleep-CLI-$version-macos-universal.tar.gz"
cp docs/CLI.md LICENSE "$stage/"
# Keep local account names, numeric IDs and extended metadata out of public archives.
(cd "$stage" && COPYFILE_DISABLE=1 tar --format ustar --uid 0 --gid 0 --uname root --gname wheel \
    -czf "$archive" neversleep CLI.md LICENSE &&
    shasum -a 256 "$archive" > "$archive.sha256")
mv "$tool" "$stage/$archive" "$stage/$archive.sha256" dist/
echo "已构建 dist/neversleep 和 dist/$archive"
