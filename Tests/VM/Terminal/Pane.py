"""Synthetic side conversation. Only the marked guest launches this in a real terminal."""
import os
import select
import sys
import tty
from pathlib import Path

if not Path("/Users/admin/.recall-lab-ready").is_file() or not sys.stdin.isatty():
    sys.exit("Requires the disposable lab desktop.")
tty.setraw(0)
width, height = os.get_terminal_size()
if width < 93 or height < 10:
    sys.exit("Need a 93-column terminal.")


def row(left, right, rail="Test list"):
    return (rail.ljust(rail_width) + "│ " + left.ljust(26) + "│" + right)[:width - 1]


narrow = sys.argv[1:] == ["narrow"]
change = Path(".signed-draft-turn")
streaming = narrow and change.is_file()
protected = streaming and change.read_text() == "protected"
update = ""
paste = b""
pasted = False
draft = ""
while True:
    wrapped = draft.startswith(("can you check", "can you verify"))
    rail_width = 26 if wrapped else 13
    controls = "⌃x a focus Command Center"
    frame = [
        row("› unrelated request", "› Check this menu"),
        row("• unrelated answer", "• The spacing needs work"),
        row("", ""),
        row("› other prompt", "› " + (draft or "Ask a follow-up question")),
        row("", ""),
        row("  GPT-5 default", "  GPT-6.2-sol default · Agent"),
        row("", "  Side from main thread · ⌃/ to switch"),
    ]
    if narrow:
        # A wrapped status makes the main conversation one row taller.
        # The trailing panel divider ends before the focused shortcut hint.
        def main(left, right, rail="Test list"):
            return (rail.ljust(rail_width) + "│ " + left.ljust(42) + "│" + right)[:width - 1]

        question = "Check the toolbar" if update == "switch" else "Check this menu"
        answer = "The spacing needs work" + (" near the logo" if update else "")
        hint = "tab to queue message · esc to interrupt" if streaming else "← for agents"
        if streaming and draft.startswith("check"):
            hint = "tab to queue"
        frame = [
            main("› " + question, "› unrelated request"),
            main("• " + answer, "• unrelated answer"),
            main("", ""),
            main("› " + (draft or "Ask a follow-up question"), ""),
            main("", "› other prompt"),
            main("  GPT-6.2-sol default · ~/work", ""),
            main("  Agent · work", "  GPT-5 default"),
            "Test list".ljust(13) + "│   " + hint,
        ]
    # Typing in Codex hides the idle hints. A long folder wraps both
    # status labels and the keyboard controls may shrink to a single chip.
    if wrapped:
        if narrow:
            frame[-3:] = [
                main("  GPT-6.2-sol default · ~/work", "  GPT-5 default"),
                main("  Long project · Main [default]", "  Separate project"),
                main("  ⌃/ for side   ⚠ 2 warnings · f2 to view", ""),
            ]
            if streaming:
                frame[2] = main("─" * 36, "")
                frame[4] = main("─" * 36, "› other prompt")
                frame[-1] = main("", "", controls)
                frame.insert(1, main("• I checked both panel widths", ""))
                if draft.startswith("can you verify") and not update:
                    frame[3:3] = [main("◦ Working (1m 20s · esc to interrupt) · 1", ""),
                                  main("background terminal running · /ps to view", ""),
                                  main("· /stop to close", "")]
                else:
                    frame.insert(3, main("Worked for 14s • 13:15" if update else "• Working (7s • esc to interrupt)", ""))
        else:
            frame = [
                row("› unrelated request", "› Check this menu"),
                row("• unrelated answer", "• The spacing needs work"),
                row("", "─" * 36),
                row("› other prompt", "› " + draft),
                row("", "─" * 36),
                row("  GPT-5 default", "  GPT-6.2-sol default · ~/work"),
                row("  Separate project", "  Long project · Agent"),
                row("", "  ⚠ 2 · f2", controls),
            ]
    sys.stdout.write(f"\033[2J\033[{height - len(frame) + 1};1H" + "\r\n".join(frame))
    sys.stdout.flush()
    # One redraw during the signed writer request, without a keyboard event.
    if streaming and not update:
        while not select.select([0], [], [], 0.025)[0]:
            signal = change.read_text()
            if signal in ("stream", "switch"):
                update = signal
                sys.stdout.write("\033[?2004h")  # Require bracketed paste after this redraw.
                break
        if update:
            continue
    data = os.read(0, 2048)
    if not data or b"\n" in data or b"\r" in data:
        sys.exit("No submissions in this fixture.")
    # Recall moves the Codex caret to the end before validating the paste.
    # This fixture only appends, so Control-E already points there.
    data = data.replace(b"\x05", b"")
    if protected and data:
        if update == "switch" or b"\x1b" in data or b"\t" in data:
            sys.exit("Unexpected input with protected clipboard.")
    elif update and data:
        if update == "switch" or pasted:
            sys.exit("Unexpected input after the turn changed or a paste landed.")
        # A paste may span multiple reads. Render only its actual received bytes.
        paste += data
        begin, end = b"\033[200~", b"\033[201~"
        if end not in paste:
            continue
        if not (paste.startswith(begin) and paste.endswith(end) and paste.count(begin) == paste.count(end) == 1):
            sys.exit("Expected a single bracketed paste.")
        data = paste[len(begin):-len(end)]
        pasted = True
    draft += data.decode("ascii")
