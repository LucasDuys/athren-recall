#!/bin/bash
# Local picker on the frozen fresh held-out set. Point RECALL_MODELS at an isolated model store (never the app's).
#   RECALL_MODELS=.work/store-old Tests/fresh.sh [cases.jsonl] [out.jsonl]
# MANIFEST_DIR=<dir with Resources/Rerank.json> scores a candidate model without touching the repo's manifest.
set -euo pipefail
source "$(dirname "$0")/../Scripts/env.sh"
[[ -n "${RECALL_MODELS:-}" && "$RECALL_MODELS" != *"Application Support"* ]] || { echo "Set RECALL_MODELS to an isolated store." >&2; exit 2; }
cases="${1:-Tests/Fresh/heldout.jsonl}"
if [[ "$cases" == Tests/Fresh/heldout.jsonl ]]; then shasum -a 256 -c Tests/Fresh/heldout.sha256 >/dev/null || { echo "Held-out set changed." >&2; exit 2; }; fi
cargo build --quiet --locked --release --offline
run="$(mktemp -d "$PWD/.work/fresh.XXXXXX")"
trap 'rm -rf "$run"' EXIT
"${swift[@]}" -O "${app[@]}" Tests/Fresh/Replay.swift -o "$run/replay"
cases="$(cd "$(dirname "$cases")" && pwd)/$(basename "$cases")"; out="${2:-$PWD/.work/fresh-local.jsonl}"
models="$(cd "$RECALL_MODELS" && pwd)"
(cd "${MANIFEST_DIR:-.}" && CFFIXED_USER_HOME="$run" RECALL_MODELS="$models" "$run/replay" "$cases" "$out")
