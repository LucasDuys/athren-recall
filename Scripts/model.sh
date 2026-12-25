#!/bin/bash
# Package the judge's reranker for the release store. <folder> holds exactly Rerank.mlmodelc, Rerank.merges and
# Tokens.json. Writes .work/release/models/Rerank-<sha256>.zip and points Resources/Rerank.json at it with the
# thresholds measured for that model. Scripts/release.sh uploads the zip once; the app downloads it once.
#   Scripts/model.sh <folder> <select> <insert> <margin> <lone>
set -euo pipefail
cd "$(dirname "$0")/.."
src=$1; shift
[[ $# -eq 4 ]] || { echo "Use Scripts/model.sh <folder> <select> <insert> <margin> <lone>" >&2; exit 2; }
[[ "$(ls "$src" | tr '\n' ' ')" == "Rerank.merges Rerank.mlmodelc Tokens.json " ]] || { echo "$src must hold only Rerank.mlmodelc, Rerank.merges, Tokens.json" >&2; exit 1; }
mkdir -p .work/release/models
tmp=.work/release/models/incoming.zip
ditto -c -k --norsrc "$src" "$tmp"
sum=$(shasum -a 256 "$tmp" | cut -d' ' -f1)
mv "$tmp" ".work/release/models/Rerank-$sum.zip"
printf '{"sha256":"%s","thresholds":[%s,%s,%s,%s]}\n' "$sum" "$@" > Resources/Rerank.json
du -h ".work/release/models/Rerank-$sum.zip"
cat Resources/Rerank.json
