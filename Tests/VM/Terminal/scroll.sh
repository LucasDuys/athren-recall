#!/bin/bash
# Called via lab.sh run terminal scroll matrix. New process, profile and
# encrypted history per trial. Always finish the matrix after an observation miss.
set -euo pipefail
[[ "$HOME" == /Users/admin && -f "$HOME/.recall-lab-ready" ]] || exit 2
cd "$HOME/lab"
good=0
bad=0
trial() {
    if .work/terminal scroll "$@"; then
        good=$((good + 1))
    else
        bad=$((bad + 1))
    fi
}
for platform in native web; do
    for dwell in 100 250 400 800 2000; do
        for direction in forward reverse; do
            for shape in disjoint overlap; do
                trial "$platform" "$dwell" "$direction" "$shape" wheel
            done
        done
    done
    for input in wheel keyboard drag; do
        trial "$platform" 400 forward disjoint "$input" off
        trial "$platform" 400 forward disjoint "$input"
        trial "$platform" 400 reverse overlap "$input" pause
    done
    trial "$platform" 400 forward disjoint wheel long
    trial "$platform" 400 reverse overlap keyboard pause long
    trial "$platform" 400 forward overlap keyboard repeated
    trial "$platform" 400 reverse overlap wheel repeated
done
printf 'Nonzero exits %s of %s. Read SCROLL counts for coverage at each speed.\n' "$bad" "$((good + bad))"
test "$bad" = 0
