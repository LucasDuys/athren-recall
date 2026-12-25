#!/bin/bash
# Headless macOS VM (Tart) for Recall end-to-end tests. Nothing here touches the
# host's screen, clipboard, keychain or privacy settings: the VM runs without a
# window, without clipboard/audio sharing and without shared folders, and every
# command goes through the Tart guest agent (`tart exec`).
#
#   lab.sh up                 boot the prepared VM or clone its golden image, check tools
#   lab.sh doctor             check the guest, both CLI signatures and the local model
#   lab.sh install [app]      stage a verified bundle in the guest (default: dist snapshot); another build and its data go first
#   lab.sh eval --app PATH    score the signed app in recall-lab-accept, or use --help for suites
#   lab.sh run desktop [rev]  build Tests/Desktop/Live.swift (working tree or a git rev) on the host, run it in the guest
#   lab.sh run older [scorer] older pages + descriptive prompts (Tests/Desktop/Older.swift; scorer none|embedding|rerank)
#   lab.sh run ladder [k=v..] glance ladder (Tests/VM/Ladder.swift): pick rate per glance, order, rest, gap;
#                             rev=<git-rev> runs it against that commit's App and Core
#   lab.sh run terminal [box|append|route|send|web|ocr|typed|replay <trials>] [ghostty|cmux|terminal|iterm|warp] [claude|codex]
#   lab.sh run terminal replies    Right Option in text fields, including LinkedIn-style posts and chats in Chrome
#                             Tests/VM/Terminal ladder: real Ghostty/cmux + Claude Code/Codex CLI on a loopback model
#   lab.sh run terminal scroll native|web ms forward|reverse disjoint|overlap wheel|keyboard|drag [pause] [long] [installed] [idle]
#   lab.sh compile            build the driver of `run terminal` on this Mac, without the guest: does it compile?
#   lab.sh clear              remove the guest's Recall (app, profile, caches, key) under the evaluator's lock
#   lab.sh sh <cmd...>        run a command in the guest's GUI session
#   lab.sh shot [out.png]     guest screenshot
#   lab.sh logs [5m]          Recall's unified log from the guest
#   lab.sh down               stop the VM
#   lab.sh reset              keep the old VM stopped and clone the golden image
set -euo pipefail
umask 077
if [[ "${1:-}" = eval || "${1:-}" = clear ]]; then export RECALL_VM=${RECALL_VM:-recall-lab-accept}; fi
VM=${RECALL_VM:-recall-lab}
GOLDEN=$VM-golden
[[ "$VM" =~ ^recall-lab(-[a-zA-Z0-9-]+)?$ && "$VM" != *-golden ]] || { echo "Use a disposable recall-lab VM." >&2; exit 2; }
REPO=$(cd "$(dirname "$0")/../.." && pwd)
STATE=${RECALL_LAB_STATE:-$HOME/.cache/$VM}
LAB=/Users/admin/lab
mkdir -p "$STATE"
# One test at a time per guest: run and install share eval.py's lock and refuse while anything holds it.
# eval.py sets RECALL_LAB_LOCKED for the commands it runs itself under that lock.
if [[ "${1:-}" =~ ^(run|install|compile)$ && -z "${RECALL_LAB_LOCKED:-}" ]]; then
    exec python3 -c 'import fcntl, os, subprocess, sys
lock = open(sys.argv[1], "a")
try:
    fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
except BlockingIOError:
    sys.exit("An evaluator or another test is using this guest. Wait for it to finish.")
os.environ["RECALL_LAB_LOCKED"] = "1"
sys.exit(subprocess.call(["bash", *sys.argv[2:]]))' "$STATE/eval.lock" "$0" "$@"
fi

g() { tart exec "$VM" "$@"; }                      # runs in the guest's Aqua session (agent is a LaunchAgent)
gs() { tart exec "$VM" /bin/bash -c "$(cat)" bash "$@"; }  # guest bash script from stdin (passed as an argument: hdiutil/sudo would eat a piped script)
# In checked chunks: the guest agent drops a large stream on stdin ("Transport became inactive").
push() { transfer "$1" /Users/admin/recall-artifacts/push.tar && g /bin/bash -c "mkdir -p '$2' && tar -C '$2' -xf /Users/admin/recall-artifacts/push.tar && rm /Users/admin/recall-artifacts/push.tar"; }
running() { tart list --format json | python3 -c 'import json,sys; sys.exit(0 if any(v["Name"]==sys.argv[1] and v["State"]=="running" for v in json.load(sys.stdin)) else 1)' "$VM"; }

boot() {
    running && return
    # --no-graphics: no window on the host. --no-clipboard/--no-audio: no host sharing.
    nohup tart run --no-graphics --no-clipboard --no-usb-accessories --no-audio --net-host "$VM" </dev/null >"$STATE/run.log" 2>&1 &
    pid=$!
    echo "$pid" >"$STATE/run.pid"
    sleep 1
    if ! kill -0 "$pid" 2>/dev/null; then cat "$STATE/run.log" >&2; exit 1; fi
    for _ in $(seq 120); do g true 2>/dev/null && break; sleep 2; done
    g true
    # Wait for the auto-login session so Accessibility, windows and screencapture work.
    for _ in $(seq 60); do g /bin/bash -c 'pgrep -x Dock -u admin >/dev/null' && return; sleep 2; done
    echo "Guest booted but no logged-in desktop session." >&2; exit 1
}

stop_vm() {
    # Shut down from inside: a plain `tart stop` powers off before recent guest writes reach disk.
    running || return 0
    g /bin/bash -c 'test "$HOME" = /Users/admin && test -f /Users/admin/.recall-lab-ready' || {
        echo 'A marked test desktop is required to stop this guest.' >&2; return 1;
    }
    g sudo /sbin/shutdown -h now >/dev/null 2>&1 || true
    for _ in $(seq 90); do running || return 0; sleep 1; done
    tart stop "$VM"
}

check_guest() {
    running || { echo "$VM is off. Run lab.sh up first." >&2; exit 1; }
    gs <<'GUEST'
set -eu
test "$HOME" = /Users/admin && test -f /Users/admin/.recall-lab-ready || { echo 'Missing the disposable lab user or marker.' >&2; exit 1; }
pgrep -x Dock -u admin >/dev/null
if /usr/sbin/netstat -nr -f inet | grep -q '^default '; then
    echo 'Start the VM with lab.sh up for host-only networking.' >&2; exit 1
fi
GUEST
}
transfer() { python3 "$REPO/Tests/VM/transfer.py" "$VM" "$1" "$2"; }
model() {
    # RECALL_MODEL_MANIFEST: the model of the app under test, when that is an older build with another one.
    local manifest="${RECALL_MODEL_MANIFEST:-$REPO/Resources/Rerank.json}" zip sha
    sha=$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1]))["sha256"])' "$manifest")
    zip="${RECALL_MODEL_ZIP:-$REPO/.work/release/models/Rerank-$sha.zip}"
    [[ -f "$zip" && $(shasum -a 256 "$zip" | cut -c1-64) == "$sha" ]] || { echo "Need the matching archive in RECALL_MODEL_ZIP ($sha)." >&2; exit 1; }
    transfer "$zip" /Users/admin/recall-artifacts/Rerank.zip
    transfer "$manifest" "$LAB/Resources/Rerank.json"
    g mkdir -p "$LAB/.work"
    g ln -sf /Users/admin/recall-artifacts/Rerank.zip "$LAB/.work/Rerank.zip"
    echo "Verified local model $sha"
}

# Compiles the test driver of `run terminal` into a folder of its own, $st. "replies" and "scroll" need a stand-in app beside it.
driver() {
    st=$(mktemp -d "$STATE/terminal.XXXXXXXX")
    trap 'rm -rf "$st"' EXIT
    mkdir -p "$st/target/release" "$st/Tests" "$st/.work"
    export CARGO_HOME="$REPO/.work/cargo" RUSTUP_HOME="$REPO/.work/rustup" PATH="$REPO/.work/cargo/bin:$PATH"
    # As Scripts/env.sh: the app links this same library, and must not carry this Mac's home folder.
    export CARGO_ENCODED_RUSTFLAGS="--remap-path-prefix=$HOME=~"$'\x1f'"--remap-path-prefix=$REPO=."
    (cd "$REPO" && MACOSX_DEPLOYMENT_TARGET=26.0 cargo build --locked --release -q)
    ditto "$REPO/App" "$st/App"; ditto "$REPO/Scripts" "$st/Scripts"; ditto "$REPO/Tests/Desktop" "$st/Tests/Desktop"; cp "$REPO/Tests/Shared.swift" "$st/Tests/"
    ditto "$REPO/Tests/VM/Terminal" "$st/Tests/VM/Terminal"; cp "$REPO/target/release/librecall.a" "$st/target/release/"
    if [[ "${1:-}" == scroll ]]; then
        cp "$REPO/Tests/VM/Feed.swift" "$st/Tests/VM/Feed.swift"
        "$st/Scripts/desktop.sh" --feed
    fi
    # The same sources give the same driver: the evaluator asks for it before every part, and compiling takes most of a minute.
    key=$(cd "$st" && { xcrun swiftc --version 2>/dev/null; find App Scripts Tests target -type f -print0 | sort -z | xargs -0 shasum -a 256; } | shasum -a 256 | cut -c1-64)
    if [[ -x "$STATE/driver/$key" ]]; then
        cp "$STATE/driver/$key" "$st/.work/terminal"
    else
        "$st/Scripts/desktop.sh" --terminal
        rm -rf "$STATE/driver"; mkdir "$STATE/driver"; cp "$st/.work/terminal" "$STATE/driver/.new" && mv "$STATE/driver/.new" "$STATE/driver/$key"
    fi
    if [[ "${1:-}" == replies ]]; then
        # A box that hides its text from AXValue, as WhatsApp's composer does (Tests/VM/ReplyBox.swift).
        mkdir -p "$st/.work/Reply Box.app/Contents/MacOS"
        printf '%s\n' '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleName</key><string>Reply Box</string><key>CFBundleExecutable</key><string>Reply Box</string><key>CFBundlePackageType</key><string>APPL</string><key>CFBundleIdentifier</key><string>nl.athren.recall.test.replybox</string><key>NSPrincipalClass</key><string>NSApplication</string></dict></plist>' >"$st/.work/Reply Box.app/Contents/Info.plist"
        xcrun swiftc "$REPO/Tests/VM/ReplyBox.swift" -o "$st/.work/Reply Box.app/Contents/MacOS/Reply Box"
        # The same box as the WhatsApp app, for what Recall does there without a click.
        ditto "$st/.work/Reply Box.app" "$st/.work/Chat Box.app"
        plutil -replace CFBundleIdentifier -string net.whatsapp.recall.test "$st/.work/Chat Box.app/Contents/Info.plist"
        ditto "$st/.work/Reply Box.app" "$st/.work/Slack Box.app"
        plutil -replace CFBundleIdentifier -string com.tinyspeck.slack.recall.test "$st/.work/Slack Box.app/Contents/Info.plist"
    fi
}

# The golden VM is prepared and authorized independently. This test command
# neither edits macOS privacy databases nor dismisses permission dialogs.
doctor() {
    check_guest
    g sw_vers -productVersion
    g /opt/homebrew/bin/python3 -c 'from compression import zstd'
    bash "$REPO/Tests/VM/tools.sh" "$VM"
    model
}
case "${1:-}" in
eval)
    shift
    exec python3 "$REPO/Tests/VM/eval.py" "$@"
    ;;
compile)
    # On this Mac only. The next run takes what this leaves.
    driver replies
    echo "The lab driver compiles."
    ;;
up)
    if ! tart list --source local -q | grep -Fx "$VM" >/dev/null; then
        tart list --source local -q | grep -Fx "$GOLDEN" >/dev/null || { echo "Need a prepared $VM or $GOLDEN. See Tests/VM/README.md." >&2; exit 1; }
        tart clone "$GOLDEN" "$VM"
    fi
    boot
    doctor
    echo "$VM ready"
    ;;
doctor) doctor ;;
install)
    check_guest
    app=${2:-$REPO/dist/Athren Recall.app}
    codesign --verify --deep --strict "$app"
    sha=$(shasum -a 256 "$app/Contents/MacOS/Recall" | cut -c1-64)
    # One build per guest: another one, and the history and key it leaves, would turn up in this one's results.
    if ! g /bin/bash -c 'test "$(shasum -a 256 "/Applications/Athren Recall.app/Contents/MacOS/Recall" 2>/dev/null | cut -c1-64)" = "$1"' bash "$sha"; then
        RECALL_LAB_LOCKED=1 bash "$0" clear
    fi
    transfer "$app" /Users/admin/recall-artifacts/recall.tar
    gs "$sha" <<'GUEST'
set -euo pipefail
app="/Applications/Athren Recall.app"
tmp=$(mktemp -d)
new="$tmp/Athren Recall.app"
mkdir "$new"
tar -C "$new" -xf "$HOME/recall-artifacts/recall.tar"
codesign --verify --deep --strict "$new"
test "$(shasum -a 256 "$new/Contents/MacOS/Recall" | cut -c1-64)" = "$1"
if pgrep -qx Recall; then echo 'Stop the previous guest Recall before installing.' >&2; exit 1; fi
if [[ -d "$app" ]]; then sudo mv "$app" "$tmp/previous.app"; fi
sudo mv "$new" "$app"
echo "Staged guest build $(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$app/Contents/Info.plist") · $1"
if [[ -d "$tmp/previous.app" ]]; then sudo rm -rf "$tmp/previous.app"; fi
rmdir "$tmp"
GUEST
    ;;
run)
    check_guest
    case "${2:-}" in
    desktop|ladder|older)
        # Same build as Scripts/desktop.sh, from a snapshot so concurrent edits in App/ don't race us.
        # `run desktop <git-rev>` builds that commit, Rust core included, to tell app drift from lab trouble.
        st="$STATE/stage"; rm -rf "$st"; mkdir -p "$st/target/release" "$st/Tests"
        # env.sh would install rustup into the snapshot unless cargo is already on PATH.
        export CARGO_HOME="$REPO/.work/cargo" RUSTUP_HOME="$REPO/.work/rustup" PATH="$REPO/.work/cargo/bin:$PATH"
        rev=""; args=()
        if [[ "$2" == ladder ]]; then
            for a in "${@:3}"; do if [[ "$a" == rev=* ]]; then rev=${a#rev=}; else args+=("$a"); fi; done
        fi
        if [[ -n "$rev" ]]; then
            git -C "$REPO" archive "$rev" App Core Cargo.toml Cargo.lock | tar -x -C "$st"
            (cd "$st" && MACOSX_DEPLOYMENT_TARGET=26.0 cargo build --locked --release -q)
            ditto "$REPO/Scripts" "$st/Scripts"; ditto "$REPO/Tests/Desktop" "$st/Tests/Desktop"; ditto "$REPO/Tests/VM" "$st/Tests/VM"
        elif [[ "$2" == desktop && -n "${3:-}" ]]; then
            git -C "$REPO" archive "$3" App Core Scripts Tests/Desktop Cargo.toml Cargo.lock | tar -x -C "$st"
            (cd "$st" && MACOSX_DEPLOYMENT_TARGET=26.0 cargo build --locked --release -q)
        else
            ditto "$REPO/App" "$st/App"; ditto "$REPO/Scripts" "$st/Scripts"; ditto "$REPO/Tests/Desktop" "$st/Tests/Desktop"
            ditto "$REPO/Tests/VM" "$st/Tests/VM"; cp "$REPO/Tests/Shared.swift" "$st/Tests/"
            cp "$REPO/target/release/librecall.a" "$st/target/release/"
        fi
        test=Tests/Desktop/Live.swift; [[ "$2" == ladder ]] && test=Tests/VM/Ladder.swift
        if [[ "$2" == older ]]; then
            test=Tests/Desktop/Older.swift; args=("${3:-rerank}")
        fi
        "$st/Scripts/desktop.sh" --compile-only "$test"
        g rm -rf "$LAB"
        push "$st/.work" "$LAB/.work"; push "$st/Tests/Desktop/Web" "$LAB/Tests/Desktop/Web"
        if [[ "$2" == older && "${3:-rerank}" == rerank ]]; then model; fi
        g /bin/bash -c "cd $LAB && rm -rf .work/browser && mkdir -p .work/browser && exec ./.work/desktop \"\$@\"" bash ${args[@]+"${args[@]}"}
        ;;
    terminal)
        # Real Ghostty and cmux running Claude Code and Codex CLI against a loopback model
        # (Tests/VM/Terminal). The host's public app bundles and CLI binaries are copied in once;
        # no login, token or config of the owner's goes with them.
        if [[ "${3:-}" == scroll && " $* " != *" installed "* ]]; then
            g /bin/bash -ec 'if pgrep -x Recall >/dev/null; then echo "Use a fresh disposable guest for the isolated observer." >&2; exit 1;fi'
        else
            bash "$REPO/Tests/VM/tools.sh" "$VM"
        fi
        g /bin/bash -ec 'if pgrep -x terminal >/dev/null || test -e "$HOME/term/provider.pid"; then echo "Another guest test is active. Finish that run first." >&2; exit 1;fi'
        driver "${3:-}"
        g mkdir -p /Users/admin/term
        push "$st/.work" "$LAB/.work"; push "$st/Tests/Desktop/Web" "$LAB/Tests/Desktop/Web"
        cp "$REPO/Tests/Clients.py" "$REPO/Tests/AgentCases.py" "$st/Tests/VM/Terminal/"
        push "$st/Tests/VM/Terminal" /Users/admin/term
        if [[ "${3:-}" == scroll && "${4:-}" == matrix ]]; then
            test "$(shasum -a 256 "$st/.work/terminal" | cut -c1-64)" = "$(g shasum -a 256 "$LAB/.work/terminal" | cut -c1-64)"
            g /bin/bash /Users/admin/term/scroll.sh
            exit 0
        fi
        if [[ "${3:-}" == --stage ]]; then
            test "$(shasum -a 256 "$st/.work/terminal" | cut -c1-64)" = "$(g shasum -a 256 "$LAB/.work/terminal" | cut -c1-64)"
            echo "Guest probe staged"
            exit 0
        fi
        if [[ " ${*:3} " == *" typed "* ]]; then model; fi
        g /bin/bash -c 'cd /Users/admin/lab && rm -rf .work/browser && mkdir -p .work/browser && exec ./.work/terminal "$@"' bash "${@:3}"
        ;;
    *) echo "Use lab.sh run desktop [git-rev] | run older [none|embedding|rerank] | run ladder [k=v..] | run terminal [box|append|route|send|web|ocr|typed] [ghostty|cmux|terminal|iterm|warp] [claude|codex]" >&2; exit 2 ;;
    esac
    ;;
sh) shift; g "$@" ;;
clear)
    # Between bundles the guest must hold no Recall and no test left over from a stopped run (provider, terminal driver,
    # lab Chrome). Take the evaluator's own lock (eval.py) so this never lands in someone's run, unless the caller holds it.
    python3 - "$STATE/eval.lock" "$VM" <<'PY'
import fcntl, os, subprocess, sys
with open(sys.argv[1], "a") as lock:
    try:
        if not os.environ.get("RECALL_LAB_LOCKED"):
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        sys.exit("An evaluator is using this guest. Clear it after that run.")
    script = ('pkill -x Recall; sleep 2; rm -rf "/Applications/Athren Recall.app" "$HOME/Library/Application Support/Athren Recall" '
              '"$HOME/Library/Caches/nl.athren.recall"; security delete-generic-password -s nl.athren.recall >/dev/null 2>&1; '
              'p=$(cat "$HOME/term/provider.pid" 2>/dev/null); test -n "$p" && kill "$p" 2>/dev/null; rm -f "$HOME/term/provider.pid"; pkill -x terminal; '
              'pkill -f "lab/.work/browse[r]/"; echo cleared')
    sys.exit(subprocess.run(["tart", "exec", sys.argv[2], "/bin/bash", "-c", script]).returncode)
PY
    ;;
shot)
    out=${2:-$STATE/shot.png}
    g screencapture -x /tmp/shot.png && g cat /tmp/shot.png >"$out" && echo "$out"
    ;;
logs) g log show --style compact --last "${2:-10m}" --predicate 'subsystem == "nl.athren.recall"' ;;
down) stop_vm ;;
reset)
    tart list --source local -q | grep -x "$GOLDEN" >/dev/null || { echo "No golden copy yet; run lab.sh up first." >&2; exit 1; }
    stop_vm; tart rename "$VM" "$VM-previous-$(date +%Y%m%d%H%M%S)"; tart clone "$GOLDEN" "$VM"
    ;;
*) sed -n 2,27p "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
