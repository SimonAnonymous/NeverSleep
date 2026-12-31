#!/bin/bash
# Install from this checkout into the current user's bin directory.
set -euo pipefail
cd "$(dirname "$0")/.."
dest="${PREFIX:-$HOME/.local}/bin"
target="$dest/neversleep"
if [[ -e "$target" || -L "$target" ]]; then
    if [[ -L "$target" ]] || ! codesign --display --verbose=2 "$target" 2>&1 |
            grep -Fx 'Identifier=io.github.SimonAnonymous.NeverSleep.cli' >/dev/null; then
        echo "已存在其他文件，未覆盖 $target" >&2
        exit 1
    fi
fi
swift build -c release --product NeverSleepCLI
src="$(swift build -c release --show-bin-path)/NeverSleepCLI"
mkdir -p "$dest"
stage="$(mktemp -d "$dest/.neversleep.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
install -m 755 "$src" "$stage/neversleep"
strip -S -x "$stage/neversleep"
codesign -s - --force --identifier io.github.SimonAnonymous.NeverSleep.cli "$stage/neversleep"
codesign --verify --strict "$stage/neversleep"
"$stage/neversleep" --version
mv -f "$stage/neversleep" "$target"
echo "已安装 $target"
case ":$PATH:" in
    *":$dest:"*) echo "运行 neversleep --help 查看用法。" ;;
    *) echo "请将 $dest 加入 PATH，或执行 \"$target\" --help。" ;;
esac
