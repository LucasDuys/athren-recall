#!/bin/bash
# Resolve.gather per keystroke on a large synthetic store, naming and plain drafts. Isolated model store only.
#   RECALL_MODELS=.work/store Tests/named-latency.sh [history rows, default 40000] [tries per word, default 1] [text repeats per page, default 16; 80 fills the 7,800 characters a page may keep]
set -euo pipefail
source "$(dirname "$0")/../Scripts/env.sh"
[[ -n "${RECALL_MODELS:-}" && "$RECALL_MODELS" != *"Application Support"* ]] || { echo "Set RECALL_MODELS to an isolated store." >&2; exit 2; }
cargo build --quiet --locked --release --offline
run="$(mktemp -d "$PWD/.work/latency.XXXXXX")"
trap 'rm -rf "$run"' EXIT
"${swift[@]}" -O "${app[@]}" Tests/Fresh/NamedLatency.swift -o "$run/latency"
models="$(cd "$RECALL_MODELS" && pwd)"
CFFIXED_USER_HOME="$run" RECALL_MODELS="$models" "$run/latency" "$@"
