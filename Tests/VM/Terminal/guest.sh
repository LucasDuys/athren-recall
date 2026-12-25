#!/bin/bash
# Runs inside the lab guest. Prepares a disposable HOME in which Claude Code and
# Codex CLI talk only to a loopback fixture model, so their real prompt boxes
# draw without any login. Nothing here reads or copies an owner credential.
#   guest.sh setup                 fresh HOME, projects and fixture model
#   guest.sh open ghostty <command> | open cmux    one terminal window
#   guest.sh stop                  stop the fixture model
#   guest.sh observed              requests the fixture model received (JSON)
set -euo pipefail
umask 077
[[ $HOME == /Users/admin && -f /Users/admin/.recall-lab-ready && -x /opt/homebrew/bin/tart-guest-agent ]] || {
    echo "Use a provisioned recall-lab guest." >&2; exit 2
}
T=/Users/admin/term
H=$T/home
PORT=58740
stop_provider() {
    [[ -s $T/provider.pid ]] || return 0
    local pid
    pid=$(cat "$T/provider.pid")
    if [[ $pid =~ ^[0-9]+$ ]] && ps -www -p "$pid" -o command= | grep -Fq "$T/Receiver.py $PORT"; then
        kill "$pid" 2>/dev/null || true
        for i in {1..20}; do kill -0 "$pid" 2>/dev/null || break; sleep 0.1; done
        if kill -0 "$pid" 2>/dev/null; then echo "Loopback fixture did not stop." >&2; exit 1; fi
    fi
    rm -f "$T/provider.pid"
}
case "$1" in
setup)
    pkill -x ghostty 2>/dev/null || true; pkill -x cmux 2>/dev/null || true
    # A permission alert is a setup failure. Never accept dialogs from the test.
    stop_provider
    rm -f "$T/armed.json" "$T/receipt.json" "$T/received-0" "$T/received-1"
    : > "$T/attempts"
    rm -rf "$H" "$T/observed.json"; mkdir -p "$H/.claude" "$H/.codex" "$H/tmp" "$H/.config/ghostty"
    for p in tandem-dashboard recall-app; do mkdir -p "$H/dev/$p"; done
    # iTerm2's first-run update prompt and restored sessions would take the keyboard.
    defaults write com.googlecode.iterm2 SUEnableAutomaticChecks -bool false
    defaults write com.googlecode.iterm2 SUHasLaunchedBefore -bool true
    defaults write com.googlecode.iterm2 NSQuitAlwaysKeepsWindows -bool false
    defaults write com.googlecode.iterm2 PromptOnQuit -bool false
    rm -rf "$HOME/Library/Saved Application State/com.googlecode.iterm2.savedState"
    # Onboarding done and both folders trusted: the CLIs open straight on their prompt.
    /usr/bin/python3 - "$H" <<'PY'
import json, sys
h = sys.argv[1]
projects = {f"{h}/dev/{p}": {"hasTrustDialogAccepted": True, "hasCompletedProjectOnboarding": True} for p in ("tandem-dashboard", "recall-app")}
json.dump({"hasCompletedOnboarding": True, "theme": "dark", "projects": projects, "autoUpdates": False}, open(f"{h}/.claude/.claude.json", "w"))
json.dump({}, open(f"{h}/.claude/settings.json", "w"))
PY
    cat > "$H/.codex/config.toml" <<TOML
model = "gpt-5"
model_provider = "fixture"
check_for_update_on_startup = false
web_search = "disabled"
[model_providers.fixture]
name = "Local fixture"
base_url = "http://127.0.0.1:$PORT/v1"
wire_api = "responses"
requires_openai_auth = false
supports_websockets = false
request_max_retries = 0
stream_max_retries = 0
[analytics]
enabled = false
[projects."$H/dev/tandem-dashboard"]
trust_level = "trusted"
[projects."$H/dev/recall-app"]
trust_level = "trusted"
TOML
    printf 'auto-update = off\nconfirm-close-surface = false\nquit-after-last-window-closed = true\nwindow-width = 104\nwindow-height = 30\nfont-size = 13\n' >"$H/.config/ghostty/config"
    cat > "$T/run.sh" <<RUN
#!/bin/bash
# \$1 = claude | codex. The window's folder names the project.
args=()
if [[ \$1 == codex ]]; then args=(--no-daemon); elif [[ \${2:-} == router ]]; then args=(--name router); fi
exec env -i HOME=$H USER=admin LOGNAME=admin LANG=en_US.UTF-8 TERM=xterm-256color COLORTERM=truecolor \\
  PATH=/Users/admin/tools/bin:/usr/bin:/bin:/usr/sbin:/sbin TMPDIR=$H/tmp/ SHELL=/bin/bash \\
  CODEX_HOME=$H/.codex CLAUDE_CONFIG_DIR=$H/.claude CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \\
  DISABLE_AUTOUPDATER=1 DISABLE_TELEMETRY=1 DISABLE_ERROR_REPORTING=1 CLAUDE_CODE_DISABLE_AUTO_MEMORY=1 \\
  ANTHROPIC_BASE_URL=http://127.0.0.1:$PORT ANTHROPIC_AUTH_TOKEN=local-fixture NO_PROXY=127.0.0.1,localhost \\
  /Users/admin/tools/bin/"\$1" "\${args[@]}"
RUN
    chmod +x "$T/run.sh"
    # The whole background job gets its own output, so a caller reading ours sees the end.
    python=/opt/homebrew/bin/python3
    "$python" -c 'from compression import zstd' || { echo "Guest needs Python 3.14+ for Codex responses." >&2; exit 1; }
    "$python" "$T/Receiver.py" "$PORT" >"$T/provider.log" 2>&1 </dev/null &
    echo $! >"$T/provider.pid"
    ;;
fullscreen)
    # Claude Code as on a wide desktop monitor: full screen, a custom status line, pictures in the transcript.
    /usr/bin/python3 - "$H" <<'PY'
import json, sys
h = sys.argv[1]
profile = json.load(open(f"{h}/.claude/.claude.json"))
json.dump(dict(profile, hasSeenAutoDefaultNudge=True), open(f"{h}/.claude/.claude.json", "w"))
json.dump({"tui": "fullscreen", "skipDangerousModePermissionPrompt": True, "permissions": {"defaultMode": "bypassPermissions"},
           "statusLine": {"type": "command", "command": "echo 'Opus | $2.26 | ctx 22% | 7d 0% | main'"}}, open(f"{h}/.claude/settings.json", "w"))
PY
    mkdir -p "$H/dev/recall-app/docs"; touch "$H/dev/recall-app/docs/header.md" # for "@docs/hea"
    # Two panes in one Ghostty field: Claude Code beside another, or over or under a shell. tmux comes from tools.sh.
    cat > "$T/panes.sh" <<PANES
#!/bin/bash
export DYLD_LIBRARY_PATH=/Users/admin/tools/tmux TERM=xterm-256color TERMINFO=/usr/share/terminfo
t="/Users/admin/tools/tmux/tmux -L recall-lab -f /dev/null"
\$t kill-server 2>/dev/null
\$t new-session -d -x 209 -y 58 -c $H/dev/recall-app $T/run.sh claude
case \$1 in
side) \$t split-window -h -c $H/dev/tandem-dashboard $T/run.sh claude ;;
shell-below) \$t split-window -v /bin/bash --norc ;;
shell-above) \$t split-window -v -b /bin/bash --norc ;;
esac
exec \$t attach
PANES
    chmod +x "$T/panes.sh"
    touch "$H/scripted" # Receiver.py answers as Claude would: tools, helpers, long answers and pauses.
    sed -i '' -e 's/CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1/CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=1/' -e 's/TERM=xterm-256color/TERM=xterm-ghostty TERM_PROGRAM=ghostty TERM_PROGRAM_VERSION=1.4.0 TERMINFO=\/Applications\/Ghostty.app\/Contents\/Resources\/terminfo/' "$T/run.sh"
    printf 'auto-update = off\nconfirm-close-surface = false\nquit-after-last-window-closed = true\nwindow-width = 209\nwindow-height = 58\nfont-size = 6\n' >"$H/.config/ghostty/config"
    ;;
inline)
    # Claude Code outside its full screen: it draws in the scrollback and leaves its last frame there.
    sed -i '' 's/"tui": "[a-z]*"/"tui": "default"/' "$H/.claude/settings.json"
    ;;
open)
    # Ghostty: a login shell in the fixture config starts the CLI, so shell integration
    # reports the folder as it does on a real Mac. Other terminals open their own shell;
    # the ladder types the command there, as a person would.
    case $2 in
    ghostty) HOME=$H open -na /Applications/Ghostty.app --args --config-default-files=false --config-file="$H/.config/ghostty/config" \
            "--input=raw:$3\\n" ;;
    cmux) open -na /Applications/cmux.app ;;
    terminal) open -a /System/Applications/Utilities/Terminal.app ;;
    iterm) open -na /Applications/iTerm.app ;;
    warp) open -na /Applications/Warp.app ;;
    esac </dev/null >/dev/null 2>&1
    ;;
stop) stop_provider ;;
ready)
    for i in {1..30}; do
        if ps -www -p "$(cat "$T/provider.pid")" -o command= | grep -Fq "$T/Receiver.py $PORT" \
            && curl --fail --silent --max-time 1 --noproxy '*' "http://127.0.0.1:$PORT/" >/dev/null; then echo ready; exit 0; fi
        sleep 0.1
    done
    exit 1 ;;
isolated)
    if /usr/sbin/netstat -nr -f inet | grep -q '^default '; then exit 1; fi
    test -f "$T/armed.json" && test -z "$(cat "$T/attempts")" || exit 1
    grep -Fx "base_url = \"http://127.0.0.1:$PORT/v1\"" "$H/.codex/config.toml" >/dev/null
    grep -F "ANTHROPIC_BASE_URL=http://127.0.0.1:$PORT " "$T/run.sh" >/dev/null
    case "$2" in claude|codex) ;; *) exit 2 ;; esac
    ps -www -p "$(cat "$T/provider.pid")" -o command= | grep -F "$T/Receiver.py $PORT" >/dev/null
    curl --silent --fail --max-time 1 --noproxy '*' "http://127.0.0.1:$PORT/" >/dev/null
    echo isolated
    ;;
observed) test -f "$T/attempts" && wc -c <"$T/attempts" ;;
esac
