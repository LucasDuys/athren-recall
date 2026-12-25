#!/bin/bash
# Called only by lab.sh after it verifies the disposable guest. Transfer public
# application bundles only. Profiles, preferences, tokens and homes stay out.
set -euo pipefail
root=$(cd "$(dirname "$0")" && pwd)
vm=$1
guest() { tart exec "$vm" "$@"; }
copy_file() { python3 "$root/transfer.py" "$vm" "$1" "/Users/admin/recall-artifacts/$2"; }
sha() { shasum -a 256 "$1" | cut -c1-64; }
in_guest() {
    guest /bin/bash -c 'test -x "$1" && test "$(shasum -a 256 "$1"|cut -c1-64)" == "$2" && codesign -v "$1"' bash "$1" "$(sha "$2")" >/dev/null 2>&1
}

for bundle in "Google Chrome" Ghostty cmux; do
    dest="/Applications/$bundle.app"
    if ! guest test -d "$dest"; then
        codesign -v "$dest"
        copy_file "$dest" app.tar
        guest /bin/bash -euc '
            tmp=$(mktemp -d)
            mkdir -p "$tmp/$1.app"
            tar -C "$tmp/$1.app" -xf "$HOME/recall-artifacts/app.tar"
            codesign -v "$tmp/$1.app"
            sudo mv "$tmp/$1.app" /Applications/
            rm "$HOME/recall-artifacts/app.tar"
            rmdir "$tmp"
        ' bash "$bundle"
    fi
done

claude=$(readlink -f "$(command -v claude)")
codex=$(readlink -f "$(command -v codex)")
if [[ "$codex" == *.js ]]; then
    codex="$(dirname "$codex")/../node_modules/@openai/codex-darwin-arm64/vendor/aarch64-apple-darwin/bin/codex"
fi
guest mkdir -p /Users/admin/tools/bin
# Copying only the executable out of a signed Claude.app loses Info.plist.
# The resulting file can match the host SHA-256 yet die with SIGKILL.
if ! in_guest /Users/admin/tools/bin/claude "$claude"; then
    codesign -v "$claude"
    if [[ "$claude" == */Contents/MacOS/claude ]]; then
        bundle=$(dirname "$(dirname "$(dirname "$claude")")")
        codesign --verify --deep --strict "$bundle"
        copy_file "$bundle" claude.tar
        guest /bin/bash -euc '
            cd "$HOME/tools"
            new=$(mktemp -d)
            mkdir "$new/claude.app"
            tar -C "$new/claude.app" -xf "$HOME/recall-artifacts/claude.tar"
            codesign --verify --deep --strict "$new/claude.app"
            "$new/claude.app/Contents/MacOS/claude" --version
            if [[ -d claude.app ]]; then mv claude.app "$new/old.app"; fi
            mv "$new/claude.app" .
            ln -sf ../claude.app/Contents/MacOS/claude bin/claude
            rm -rf "$new"; rm "$HOME/recall-artifacts/claude.tar"
        '
    else
        copy_file "$claude" claude
        guest install -m 755 /Users/admin/recall-artifacts/claude /Users/admin/tools/bin/claude
    fi
fi
if ! in_guest /Users/admin/tools/bin/codex "$codex"; then
    codesign -v "$codex"
    copy_file "$codex" codex
    guest install -m 755 /Users/admin/recall-artifacts/codex /Users/admin/tools/bin/codex
fi
in_guest /Users/admin/tools/bin/claude "$claude"
in_guest /Users/admin/tools/bin/codex "$codex"
# Split panes (claude-drafts). Optional: without it on this Mac those scenes are reported as skipped.
if command -v tmux >/dev/null && ! guest test -x /Users/admin/tools/tmux/tmux; then
    kit=$(mktemp -d)
    cp "$(readlink -f "$(command -v tmux)")" "$kit/tmux"
    otool -L "$kit/tmux" | awk '/homebrew/ {print $1}' | while read -r lib; do cp -L "$lib" "$kit/"; done
    chmod 755 "$kit"/*
    copy_file "$kit" tmux.tar
    guest /bin/bash -euc 'mkdir -p "$HOME/tools/tmux" && tar -C "$HOME/tools/tmux" -xf "$HOME/recall-artifacts/tmux.tar" && rm "$HOME/recall-artifacts/tmux.tar"'
    rm -rf "$kit"
fi
# The signed app discovers ordinary user installs, not the harness's
# private tools/ directory. Never shadow an existing client in the guest.
guest /bin/bash -euc '
    [[ "$HOME" == /Users/admin && -f "$HOME/.recall-lab-ready" ]] || exit 2
    cd "$HOME"
    mkdir -p .local/bin
    [[ "$(cd .local/bin && pwd -P)" == "$HOME/.local/bin" ]] || exit 2
    for tool in codex claude; do
        if [[ ! -e ".local/bin/$tool" && ! -L ".local/bin/$tool" ]]; then
            ln -s "../../tools/bin/$tool" ".local/bin/$tool"
        fi
        if [[ ! ".local/bin/$tool" -ef "tools/bin/$tool" ]]; then
            echo "Guest already has a different $tool. Use a fresh guest." >&2
            exit 2
        fi
    done'
guest /Users/admin/tools/bin/claude --version
guest /Users/admin/tools/bin/codex --version
