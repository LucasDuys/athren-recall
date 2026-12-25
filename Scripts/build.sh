#!/bin/bash
source "$(dirname "$0")/env.sh"
cargo build --locked --release
stage=$(mktemp -d .work/build.XXXXXX)
rm -f dist/commit.txt
bundle="$stage/Athren Recall.app"
output="dist/Athren Recall.app"
resources="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Helpers" "$resources" dist
cp App/Info.plist "$bundle/Contents/"
cp -R Resources/. "$resources/"
cargo metadata --offline --locked --format-version 1 --filter-platform aarch64-apple-darwin | python3 Scripts/notices.py > "$resources/ThirdParty.txt"
"${swift[@]}" App/Memory.swift App/Design.swift App/Motion.swift Scripts/Icon.swift -o .work/icon
.work/icon "$stage/Recall.iconset"
iconutil --convert icns -o "$resources/Recall.icns" "$stage/Recall.iconset"
"${swift[@]}" -O -Xlinker -dead_strip App/*.swift -o "$bundle/Contents/MacOS/Recall"
strip -x "$bundle/Contents/MacOS/Recall"
"${rank_helper[@]}" -o "$bundle/Contents/Helpers/RecallRank"
strip -x "$bundle/Contents/Helpers/RecallRank"
if grep -rlF -- "$HOME/" "$bundle"; then echo "The app above names this Mac's home folder. Don't ship it." >&2; exit 1; fi
bash Scripts/sign.sh "$bundle"
codesign --verify --strict --deep --verbose=2 "$bundle"
"$bundle/Contents/MacOS/Recall" --version
if [[ -e "$output" ]]; then mv "$output" "$stage/previous.app"; fi
mv "$bundle" "$output"
ditto -c -k --sequesterRsrc --keepParent "$output" "$stage/Athren-Recall.zip"
mv "$stage/Athren-Recall.zip" dist/Athren-Recall.zip
# Which commit this is, for Scripts/gate.sh and Scripts/release.sh. With uncommitted changes it is none.
if [[ -z "$(git status --porcelain)" ]]; then git rev-parse HEAD; else echo "uncommitted changes"; fi > dist/commit.txt
du -sh "$output" dist/Athren-Recall.zip
