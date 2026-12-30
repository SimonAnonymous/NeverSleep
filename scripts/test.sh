#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
args=(--disable-xctest)
plugin="$(xcode-select -p)/usr/lib/swift/host/plugins/testing"
if [[ -d "$plugin" ]]; then
    args+=(-Xswiftc -plugin-path -Xswiftc "$plugin")
fi
swift test "${args[@]}"
