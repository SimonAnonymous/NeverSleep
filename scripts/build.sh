#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if (( $# > 1 )); then echo "请只指定一种打包方式。" >&2; exit 2; fi
flags=(-c release)
output=dist
signing=(-s - --force)
case "${1:-}" in
    "") ;;
    --universal) flags+=(--arch arm64 --arch x86_64) ;;
    --notarize)
        flags+=(--arch arm64 --arch x86_64)
        output=dist/notarized
        : "${DEVELOPER_ID_APPLICATION:?请指定钥匙串中 Developer ID Application 证书的完整名称}"
        : "${NOTARY_PROFILE:?请指定 notarytool 的钥匙串配置名称}"
        # Require one valid signing identity with the exact requested name.
        identity="$(security find-identity -v -p codesigning | awk -F'"' '
            $2 ~ /^Developer ID Application: / && $2 == ENVIRON["DEVELOPER_ID_APPLICATION"] {
                split($1, parts, " "); print parts[2]
            }')"
        if ! [[ "$identity" =~ ^[[:xdigit:]]{40}$ ]]; then
            echo "未找到唯一有效的 Developer ID Application 签名身份，已停止。" >&2
            exit 1
        fi
        xcrun --find stapler >/dev/null
        xcrun notarytool history --keychain-profile "$NOTARY_PROFILE" >/dev/null
        signing=(--sign "$identity" --force --options runtime --timestamp)
        ;;
    *) echo "用法：$0 [--universal | --notarize]" >&2; exit 2 ;;
esac
swift build "${flags[@]}"
bin="$(swift build "${flags[@]}" --show-bin-path)"
mkdir -p .build "$output"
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
    if [[ $# -gt 0 ]]; then
        arches=" $(lipo -archs "$exe") "
        [[ $arches == *" arm64 "* && $arches == *" x86_64 "* ]]
    fi
done
codesign "${signing[@]}" --identifier io.github.SimonAnonymous.NeverSleep.LidGuard "$app/Contents/MacOS/LidGuard"
codesign "${signing[@]}" "$app"
codesign --verify --strict --deep --verbose=2 "$app"
version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")"
archive="NeverSleep-$version.zip"
if [[ ${1:-} == --notarize ]]; then
    ditto -c -k --norsrc --keepParent "$app" "$stage/submit.zip"
    xcrun notarytool submit "$stage/submit.zip" --keychain-profile "$NOTARY_PROFILE" \
        --wait --output-format plist >"$stage/result.plist"
    submission="$(plutil -extract id raw "$stage/result.plist")"
    status="$(plutil -extract status raw "$stage/result.plist")"
    echo "Apple 公证请求 ${submission}，状态 ${status}"
    if [[ "$status" != Accepted ]]; then
        echo "公证未通过，未生成新安装包。请用 notarytool log 查看本次请求。" >&2
        exit 1
    fi
    xcrun stapler staple "$app"
    xcrun stapler validate "$app"
    codesign --verify --strict --deep "$app"
    spctl --assess --type execute --verbose=2 "$app"
fi
# Package only after stapling, so offline users receive the ticket as well.
ditto -c -k --norsrc --keepParent "$app" "$stage/$archive"
(cd "$stage" && shasum -a 256 "$archive" > "$archive.sha256")
rm -rf "$output/NeverSleep.app"
mv "$app" "$stage/$archive" "$stage/$archive.sha256" "$output/"
echo "已构建 $output/NeverSleep.app 和 $output/$archive"
