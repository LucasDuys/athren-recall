#!/bin/bash
# The full test of a build, one command: Scripts/gate.sh <build>. Results in .work/gate/<build>/. See Scripts/gate.py --help.
exec python3 -B "$(dirname "$0")/gate.py" "$@"
