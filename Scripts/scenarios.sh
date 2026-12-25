#!/bin/bash
set -euo pipefail
split="${1:-development}"
case "$split" in
    development|holdout|all) ;;
    *) echo "Use Scripts/scenarios.sh [development|holdout|all]" >&2; exit 2 ;;
esac
source "$(dirname "$0")/env.sh"
run="$(mktemp -d .work/recall-scenarios.XXXXXX)"
echo "Scenario evidence: $PWD/$run"
trap 'rm -f "$run/export" "$run/replay"' EXIT

# This target has no app code. A changed fixture must be reconciled before measuring.
xcrun swiftc -swift-version 5 -parse-as-library -D SCENARIOS_MANIFEST Tests/Scenarios/Cases.swift -o "$run/export"
"$run/export" > "$run/manifest.jsonl"
actual="$(shasum -a 256 "$run/manifest.jsonl" | awk '{print $1}')"
if [[ "$actual" != "$(cat Tests/Scenarios/manifest.sha256)" ]]; then
    echo "Manifest changed. Inspect the scenario diff before running." >&2
    exit 2
fi
cargo build --locked --release
"${swift[@]}" -O "${app[@]}" Tests/{Scenarios,Scenarios/Cases}.swift -o "$run/replay"
{
    date -u '+%Y-%m-%dT%H:%M:%SZ'
    sw_vers
    xcrun swiftc --version
    rustc --version
    echo "$split"
    shasum -a 256 "$run/manifest.jsonl" "$run/replay" target/release/librecall.a Core/*.rs App/*.swift Tests/{Scenarios,Scenarios/Cases}.swift
} > "$run/build.txt"
"$run/replay" "$run" "$split"
