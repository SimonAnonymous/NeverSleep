#!/bin/bash
# Only the pure Swift lease and an in-memory device are linked into this test.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
work="$(mktemp -d .build/lid-stress.XXXXXX)"
trap 'rm -rf "$work"' EXIT
swiftc -swift-version 6 -O Sources/WakeCore/LidLease.swift scripts/LidStress.swift -o "$work/stress"
(
  cd "$work"
  export NEVERSLEEP_STRESS_DIR="$(pwd -P)"
  ./stress
)
