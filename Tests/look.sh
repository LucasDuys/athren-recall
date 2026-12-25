#!/bin/bash
# Pictures of every screen, light and dark: Tests/look.sh [--large] [--scroll] [part ...]. Output in .work/look or $LOOK_OUT.
# LOOK_APP=<folder>: draw another copy of App/ instead, for before and after.
# Its own home folder, so it never meets the user's history, settings or agent files.
cd "$(dirname "$0")/.."
large=; args=()
for a in "$@"; do [ "$a" = --large ] && large=1 || args+=("$a"); done
source Scripts/env.sh
[ -f target/release/librecall.a ] || cargo build --locked --release
bin=.work/look-preview; opt=(-Onone); src=${LOOK_APP:-App}
files=(); for f in "$src"/*.swift; do [[ "$f" == */Main.swift ]] || files+=("$f"); done
[ -n "$large" ] && { bin=$bin-large; opt+=(-D RECALL_LARGE_TEXT_TEST); }
[[ " ${args[*]-} " == *" --scroll "* ]] && { bin=$bin-fast; opt=(-O "${opt[@]:1}"); }
[ "$src" = App ] || bin=$bin-other
if [ ! -x "$bin" ] || [ -n "$(find "$src" Tests/LookPreview.swift Tests/LookScroll.swift -newer "$bin" -name '*.swift' | head -1)" ]; then
    "${swift[@]}" "${opt[@]}" "${files[@]}" Tests/LookPreview.swift Tests/LookScroll.swift -o "$bin"
fi
home=$(mktemp -d /tmp/look-home-XXXXXX); trap 'rm -rf "$home"' EXIT
HOME=$home CFFIXED_USER_HOME=$home "$bin" ${args[@]+"${args[@]}"}
