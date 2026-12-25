"""Split Codex fixture with a wrapping UTF-8 prompt and no submission path."""
import codecs
import os
import sys
import tty
from pathlib import Path

if not Path("/Users/admin/.recall-lab-ready").is_file() or not sys.stdin.isatty():
    sys.exit("Requires the disposable lab desktop.")
width, height = os.get_terminal_size()
if width < 93 or height < 12:
    sys.exit("Need a 93-column terminal.")
tty.setraw(0)
title = "Codex" if sys.argv[1:] == ["branded"] else "Menu spacing"
sys.stdout.write(f"\033]2;{title}\007")


def row(left, right):
    return "Test list".ljust(13) + "│ " + left.ljust(26) + "│" + right


columns = width - len(row("", "› ")) - 1
decoder = codecs.getincrementaldecoder("utf-8")()
draft = ""
while True:
    text = draft or "Ask a follow-up question"
    frame = [
        row("› unrelated request", "› Check this menu"),
        row("• unrelated answer", "• The spacing needs work"),
        row("", ""),
        row("› other prompt", "› " + text[:columns]),
        *(row("", "  " + text[i:i + columns]) for i in range(columns, len(text), columns)),
        row("", ""),
        row("  GPT-5 default", "  GPT-6.2-sol default · Agent"),
        row("", "  Side from main thread · ⌃/ to switch"),
    ]
    sys.stdout.write(f"\033[2J\033[{height - len(frame) + 1};1H" + "\r\n".join(frame))
    sys.stdout.flush()
    data = os.read(0, 2048)
    # Control-E is Recall's move-to-end. Tab can submit a Codex draft just like Return.
    if not data or any(b < 32 and b != 5 for b in data):
        sys.exit("Unexpected control key in the prompt.")
    draft += decoder.decode(data.replace(b"\x05", b""))
