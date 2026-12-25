#!/bin/bash
# Publish dist/Athren-Recall.zip (from Scripts/build.sh), and the judge's model zip once, to the public Vercel Blob store.
# Installed copies pick it up within four hours. Needs .work/release/.env.local from `vercel env pull`.
#   Scripts/release.sh <build>             looks at every condition and publishes nothing
#   Scripts/release.sh <build> --publish   publishes; then run Scripts/verify-public.sh <build>
# Only the app that passed the whole of Scripts/gate.sh goes out. Safe to start again: it looks at what is public first.
set -euo pipefail
cd "$(dirname "$0")/.."
no() { echo "NOT RELEASED: $*" >&2; exit 1; }
[[ "${1:-}" =~ ^[0-9]+$ && ( $# = 1 || "${2:-}" == --publish ) ]] || { echo "Use Scripts/release.sh <build> [--publish]" >&2; exit 2; }
verdict=$(Scripts/gate.sh "$1" --check) || no "${verdict##*$'\n'}"
echo "$verdict"
# The store installed copies update from: RecallReleases in App/Info.plist (Updater.releases).
base=$(/usr/libexec/PlistBuddy -c 'Print :RecallReleases' App/Info.plist)
[[ -n "$base" ]] || { echo "App/Info.plist has no RecallReleases store to publish to." >&2; exit 1; }
app="dist/Athren Recall.app"
zip=dist/Athren-Recall.zip
codesign --verify --deep --strict "$app"
build=$(defaults read "$PWD/$app/Contents/Info" CFBundleVersion)
sum=$(shasum -a 256 "$zip" | cut -d' ' -f1)
name="Athren-Recall-$build.zip"
[[ "$build" == "$1" ]] || no "dist/ holds build $build"
now=$(curl -fsS --max-time 20 "$base/latest.json") || no "the store does not answer"
echo "Public now: $now"
public=$(plutil -extract build raw - <<< "$now")
if [[ "$public" == "$build" && "$now" == *"$sum"* ]]; then echo "Build $build is public already."; exit 0; fi
[[ "$public" -lt "$build" ]] || no "build $public is public, so $build is not newer"
battery=$(pmset -g batt)
[[ "$battery" == *"AC Power"* || $(grep -oE '[0-9]+%' <<< "$battery" | head -1 | tr -d %) -gt 40 ]] || no "the battery is low and the Mac is not charging"
[[ $(( $(date +%s) - $(sysctl -n kern.waketime | sed 's/.*[^u]sec = \([0-9]*\),.*/\1/') )) -gt 300 ]] || no "the Mac was asleep less than five minutes ago"
# The judge's model ships once beside the app (App/ModelStore.swift), named by its hash: upload it only if new.
model=$(sed -n 's/.*"sha256":"\([0-9a-f]\{64\}\)".*/\1/p' Resources/Rerank.json)
modelzip=$PWD/.work/release/models/Rerank-$model.zip
[[ -n "$model" && -f "$modelzip" && "$(shasum -a 256 "$modelzip" | cut -d' ' -f1)" == "$model" ]] ||
    { echo "Resources/Rerank.json names a model that .work/release/models does not hold. Run Scripts/model.sh." >&2; exit 1; }
if [[ "${2:-}" != --publish ]]; then echo "All conditions hold. Nothing was published: Scripts/release.sh $build --publish does that."; exit 0; fi
caffeinate -i -w $$ &
BLOB_READ_WRITE_TOKEN=$(sed -n 's/^BLOB_READ_WRITE_TOKEN="\{0,1\}\([^"]*\)"\{0,1\}$/\1/p' .work/release/.env.local)
export BLOB_READ_WRITE_TOKEN
# The Vercel CLI reads .env files in its working folder, so publish from an empty one.
stage=$(mktemp -d)
trap 'rm -rf -- "$stage"' EXIT
cp "$zip" "$stage/$name"
printf '{"build":%s,"url":"%s/%s","sha256":"%s"}\n' "$build" "$base" "$name" "$sum" > "$stage/latest.json"
# The download for new users: the app and its install notes, always the newest build.
mkdir "$stage/Athren Recall"
ditto "$app" "$stage/Athren Recall/Athren Recall.app"
cp "Scripts/How to install.txt" "$stage/Athren Recall/"
(cd "$stage" && ditto -c -k --norsrc --keepParent "Athren Recall" Athren-Recall.zip)
cd "$stage"
# A published build never changes. Republishing the same build only refreshes the other files.
if curl -fsS "$base/$name" -o published.zip 2>/dev/null; then
    [[ "$(shasum -a 256 published.zip | cut -d' ' -f1)" == "$sum" ]] || { echo "Build $build is already published with other contents. Bump the build number." >&2; exit 1; }
else
    vercel blob put "$name" --access public --pathname "$name" --non-interactive > /dev/null
fi
if ! curl -fsSI "$base/models/Rerank-$model.zip" > /dev/null 2>&1; then
    cp "$modelzip" "Rerank-$model.zip"
    vercel blob put "Rerank-$model.zip" --access public --pathname "models/Rerank-$model.zip" --non-interactive > /dev/null
fi
vercel blob put Athren-Recall.zip --access public --pathname Athren-Recall.zip --allow-overwrite true --cache-control-max-age 60 --non-interactive > /dev/null
vercel blob put latest.json --access public --pathname latest.json --allow-overwrite true --cache-control-max-age 0 --non-interactive > /dev/null
curl -fsS "$base/latest.json"
echo "Download for new users: $base/Athren-Recall.zip"
