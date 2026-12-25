#!/bin/bash
source "$(dirname "$0")/env.sh"
cargo build --locked --release
"${swift[@]}" "${app[@]}" Tests/ReferenceEval.swift -o .work/reference-eval
.work/reference-eval "$@"
