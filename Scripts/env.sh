#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
umask 077
export MACOSX_DEPLOYMENT_TARGET=26.0
mkdir -p .work
if [[ -x .work/cargo/bin/cargo ]] || ! command -v cargo >/dev/null; then
    export CARGO_HOME="$PWD/.work/cargo" RUSTUP_HOME="$PWD/.work/rustup"
    export PATH="$CARGO_HOME/bin:$PATH"
    if [[ ! -x "$CARGO_HOME/bin/cargo" ]]; then
        [[ "$(uname -m)" == arm64 ]] || { echo "Use an Apple silicon Mac." >&2; exit 1; }
        # A versioned rustup-init never changes, so its pinned hash stays valid (the unversioned "dist" one changes
        # with every rustup release and broke fresh clones). Hash from the .sha256 file published beside it.
        curl -fsSL --retry 3 --retry-all-errors "https://static.rust-lang.org/rustup/archive/1.29.4/aarch64-apple-darwin/rustup-init" -o .work/rustup-init
        # Explicit, not via set -e: callers that source this inside a condition ignore errexit.
        if ! echo '217d1f3386b158fa54c14e234bf59b060abfb955d511e2603e94ace0467796f8  .work/rustup-init' | shasum -a 256 -c - >/dev/null; then
            rm -f .work/rustup-init
            echo "rustup-init failed its checksum: not running it. Put the shared toolchain on PATH instead." >&2
            return 1 2>/dev/null || exit 1
        fi
        chmod 700 .work/rustup-init
        .work/rustup-init -y --no-modify-path --profile minimal --component rustfmt --component clippy --default-toolchain 1.100.1
    fi
fi
# Panic messages name source files. Without this they carry the builder's home folder into the app.
export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"$'\x1f'"--remap-path-prefix=$PWD=."
swift_base=(xcrun swiftc -swift-version 5 -parse-as-library -whole-module-optimization -target arm64-apple-macos26.0)
swift=("${swift_base[@]}" -import-objc-header App/Recall.h -framework Security -framework CoreFoundation -L target/release -lrecall)
rank_helper=("${swift_base[@]}" -O -Xlinker -dead_strip App/Rerank.swift App/RankWire.swift App/Recognition.swift Scripts/RankHelper.swift)
# macOS keeps a compiled copy of the ranking model (138 MB) for each program and each place it loads it from, for ever. What a
# test program compiled in this run replaces its own older copies. The model store check loads from a temporary folder, so its
# copy is never used again. Never RecallRank or nl.athren.recall: the installed app uses those.
compiled_models() {
    find "$HOME/Library/Caches/$1/com.apple.e5rt.e5bundlecache" -mindepth 2 -maxdepth 2 -type d 2>/dev/null | grep -E '/[0-9A-F]{64}$' | sort || true
}
model_programs=(test-app test-ask test-replies test-reply-reliability test-about test-sessions test-ui test-rank test-rerank test-model-store describe
    trace trace-million ghost-latency reference-eval native-controls native-large-controls)
models_before=$(for name in "${model_programs[@]}"; do compiled_models "$name"; done)
forget_compiled_models() {
    local name now new folder
    for name in "${model_programs[@]}"; do
        now=$(compiled_models "$name")
        new=$(comm -13 <(echo "$models_before" | sort) <(echo "$now"))
        [[ -n "$new" ]] || continue
        if [[ "$name" != test-model-store ]]; then now=$(comm -23 <(echo "$now") <(echo "$new")); fi
        while read -r folder; do if [[ -n "$folder" ]]; then rm -rf -- "$folder"; fi; done <<< "$now"
    done
}
trap forget_compiled_models EXIT
app=()
for file in App/*.swift; do
    if [[ "$file" != App/Main.swift ]]; then app+=("$file"); fi
done
# Every test program can start its stand-ins and say that it could not run. The app never holds this file: Scripts/build.sh compiles App/ only.
if [[ -f Tests/Shared.swift ]]; then app+=(Tests/Shared.swift); fi
