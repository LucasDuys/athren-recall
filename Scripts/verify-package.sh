#!/bin/bash
source "$(dirname "$0")/env.sh"
archive=dist/Athren-Recall.zip
stage=$(mktemp -d .work/verify.XXXXXX)
trap 'rm -rf -- "$stage"' EXIT
ditto -x -k "$archive" "$stage"
bundle="$stage/Athren Recall.app"
binary="$bundle/Contents/MacOS/Recall"
rank="$bundle/Contents/Helpers/RecallRank"
date -u '+%FT%TZ'
sw_vers
sysctl -n machdep.cpu.brand_string hw.memsize
shasum -a 256 "$archive" "$binary" "$rank"
codesign --verify --strict "$rank"
codesign -dv "$rank" 2>&1 | grep -Fx 'Identifier=nl.athren.recall.rank'
cmp "$rank" "dist/Athren Recall.app/Contents/Helpers/RecallRank"
codesign --verify --deep --strict --verbose=2 "$bundle"
codesign -d -r- "$bundle" 2>&1 | grep 'designated =>'
codesign -dvv "$bundle" 2>&1 | grep -E '^(Identifier|Signature|TeamIdentifier|Authority|CDHash)='
cmp "$binary" "dist/Athren Recall.app/Contents/MacOS/Recall"
du -sh "$archive" "$bundle"
"$binary" --version
"$binary" --self-check
if [ -x /usr/bin/sandbox-exec ]; then
    echo "Repeat with IP network denied to the app process"
    /usr/bin/sandbox-exec -p '(version 1)(allow default)(deny network-outbound (remote ip "*:*"))(deny network-inbound (local ip "*:*"))' "$binary" --self-check
fi
if spctl --assess --type execute --verbose=2 "$bundle"; then
    echo 'Gatekeeper accepted this machine-local copy.'
else
    echo 'Gatekeeper did not accept the package for outside distribution.'
fi
