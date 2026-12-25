#!/bin/bash
# Optional development comparison on generated fixtures. Never install models.
# RECALL_MODELS points to the existing Recall scorer. PYTHON can select an
# existing offline sentence-transformers environment for --model / --reranker.
set -euo pipefail
if [[ -z "${RECALL_MODELS:-}" || ! -d "$RECALL_MODELS" ]]; then
    echo 'Point RECALL_MODELS at the isolated test model store.' >&2
    exit 2
fi
if ! command -v cargo >/dev/null && [[ ! -x "$(dirname "$0")/../.work/cargo/bin/cargo" ]]; then
    echo "An existing Rust toolchain is required." >&2
    exit 2
fi
source "$(dirname "$0")/../Scripts/env.sh"
cargo build --quiet --locked --release --offline
run="$(mktemp -d "$PWD/.work/shadow.XXXXXX")"
trap 'rm -rf "$run"' EXIT
"${swift[@]}" -O "${app[@]}" Tests/MemoryShadow.swift -o "$run/shadow"
HF_HUB_OFFLINE=1 TRANSFORMERS_OFFLINE=1 HF_HUB_DISABLE_TELEMETRY=1 \
    "${PYTHON:-python3}" -IBu Tests/memory-shadow.py "$run/shadow" "$@"
