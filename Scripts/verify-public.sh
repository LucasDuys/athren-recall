#!/bin/bash
# After Scripts/release.sh: the public files of a build are the tested ones, and every older public build updates to them.
#   Scripts/verify-public.sh <build>
set -euo pipefail
cd "$(dirname "$0")/.."
[[ "${1:-}" =~ ^[0-9]+$ && $# = 1 ]] || { echo "Use Scripts/verify-public.sh <build>" >&2; exit 2; }
build=$1; app="Athren Recall.app"; exe=Contents/MacOS/Recall; base=$(/usr/libexec/PlistBuddy -c 'Print :RecallReleases' App/Info.plist)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT; mkdir "$work/drop" "$work/new"; bad=0
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
same() { if [[ -n "$2" && "$2" == "$3" ]]; then echo "same: $1"; else echo "DIFFERENT: $1"; bad=1; fi; }
if [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "dist/$app/Contents/Info.plist" 2>/dev/null)" != "$build" ]]; then echo "dist/ does not hold build $build to compare with."; exit 1; fi
get() { curl -fsS --retry 3 --max-time 300 -H 'Cache-Control: no-cache' "$base/$1" -o "$2" || { echo "NOT PUBLIC: $1 cannot be downloaded."; exit 1; }; }
get latest.json "$work/drop/latest.json"; get "Athren-Recall-$build.zip" "$work/drop/Athren-Recall-$build.zip"; get Athren-Recall.zip "$work/new.zip"
same "the feed names build $build" "$(plutil -extract build raw "$work/drop/latest.json")" "$build"
same "the feed's checksum" "$(plutil -extract sha256 raw "$work/drop/latest.json")" "$(sha dist/Athren-Recall.zip)"
same "the update" "$(sha "$work/drop/Athren-Recall-$build.zip")" "$(sha dist/Athren-Recall.zip)"
ditto -x -k "$work/new.zip" "$work/new"
new="$work/new/Athren Recall/$app"
same "the app for new users" "$(sha "$new/$exe" 2>/dev/null || true)" "$(sha "dist/$app/$exe")"
if codesign --verify --deep --strict "$new"; then echo "same: its signature"; else echo "DIFFERENT: its signature is not valid"; bad=1; fi
Scripts/upgrades.sh "$build" "$work/drop" || bad=1
if [[ $bad = 0 ]]; then echo "PUBLIC: build $build is out and is the tested one."; else echo "NOT RIGHT: look at the lines above."; fi
exit $bad
