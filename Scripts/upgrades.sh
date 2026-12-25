#!/bin/bash
# Every public build from 51 on, updated to a new one in a scratch folder with the app's own updater.
#   Scripts/upgrades.sh <build>            to dist/, as if it were published
#   Scripts/upgrades.sh <build> <folder>   to the latest.json and zip in that folder (Scripts/verify-public.sh)
#   Scripts/upgrades.sh fetch              only fetch the public builds; prints "public <newest>"
# The older apps stay in ~/.cache/recall-builds/<build>/. A build put there by hand is updated too. All from 51 to the newest
# older one have to be there: one that was never public (52 to 56), or not yet, has to be put there by hand. With one missing,
# nothing passes.
source "$(dirname "$0")/env.sh"
first=51; app="Athren Recall.app"; old="$HOME/.cache/recall-builds"; base=$(/usr/libexec/PlistBuddy -c 'Print :RecallReleases' App/Info.plist)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
sha() { shasum -a 256 "$1" | cut -d' ' -f1; }
fetch() {
    local newest zip n code
    mkdir -p "$old"
    curl -fsS --retry 3 --max-time 30 "$base/latest.json" -o "$work/public.json" || return 1
    newest=$(plutil -extract build raw "$work/public.json")
    zip=$(plutil -extract sha256 raw "$work/public.json")
    for ((n = first; n <= newest; n++)); do
        # The newest one can have been put there before it was public, and then be another one.
        if [[ -d "$old/$n/$app" ]] && [[ $n -lt $newest || "$(cat "$old/$n/zip.sha256" 2>/dev/null)" == "$zip" ]]; then continue; fi
        code=$(curl -sS --retry 3 --max-time 300 "$base/Athren-Recall-$n.zip" -o "$work/$n.zip" -w '%{http_code}') || return 1
        [[ "$code" == 404 ]] && continue  # Never public.
        mkdir "$work/$n"
        [[ "$code" == 200 ]] && ditto -x -k "$work/$n.zip" "$work/$n" && codesign --verify --deep --strict "$work/$n/$app" \
            && [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$work/$n/$app/Contents/Info.plist")" == "$n" ]] || { echo "The public build $n is not usable." >&2; return 1; }
        [[ $n -lt $newest || "$(sha "$work/$n.zip")" == "$zip" ]] || { echo "The public build $n is not the one its feed names." >&2; return 1; }
        sha "$work/$n.zip" > "$work/$n/zip.sha256"
        rm -rf "${old:?}/$n"; mv "$work/$n" "$old/$n"
    done
    echo "public $newest"
}
if [[ "${1:-}" == fetch ]]; then fetch; exit; fi
build=$1; drop=${2:-}
fetch || { echo "The public builds could not be fetched, so the updates are not checked."; exit 75; }
missing=(); early=(); newest=$(plutil -extract build raw "$work/public.json")
for ((n = first; n < build; n++)); do [[ -d "$old/$n/$app" ]] || missing+=("$n"); done
if [[ ${#missing[@]} -gt 0 ]]; then echo "Not checked: build ${missing[*]} is not in $old."; exit 75; fi
if [[ -z "$drop" ]]; then
    drop="$work/drop"; mkdir "$drop"; cp dist/Athren-Recall.zip "$drop/Athren-Recall-$build.zip"
    printf '{"build":%s,"url":"%s/Athren-Recall-%s.zip","sha256":"%s"}\n' "$build" "$base" "$build" "$(sha dist/Athren-Recall.zip)" > "$drop/latest.json"
fi
xcrun swiftc -swift-version 5 -parse-as-library App/Updater.swift Tests/VerifyDelivery.swift -o "$work/verify" 2> "$work/errors" || { cat "$work/errors"; exit 1; }
bin=$(sha "dist/$app/Contents/MacOS/Recall"); good=(); bad=()
for n in $(ls "$old" | grep -E '^[0-9]+$' | sort -n); do
    [[ "$n" -lt "$build" ]] || continue
    if "$work/verify" "$old/$n/$app" "$drop" "$work/replay-$n" "$build" "$bin" > "$work/said" 2>&1; then good+=("$n"); [[ $n -le $newest ]] || early+=("$n"); else bad+=("$n"); echo "$n: $(tail -1 "$work/said")"; fi
    rm -rf "$work/replay-$n"
done
if [[ ${#bad[@]} -gt 0 ]]; then echo "updates to $build failed from ${bad[*]}"; exit 1; fi
if [[ ${#good[@]} -eq 0 ]]; then echo "No older build to update from."; exit 75; fi
echo "updates to $build from ${good[*]}$([[ ${#early[@]} = 0 ]] || echo " · not public yet: ${early[*]}")"
