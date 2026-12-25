# Contributing

Bug reports and pull requests are welcome. What you contribute is published under the [MIT licence](../LICENSE) of this repository.

## Before you open a pull request

1. Build: `Scripts/build.sh` (put `RECALL_LOCAL_SIGNING=1` in front the first time, so macOS keeps your permissions across rebuilds).
2. Test: `Scripts/check.sh` and `Scripts/check.sh --lint` must pass. Run the other modes in `Scripts/check.sh` that cover what you changed; [docs/DEVELOPMENT.md](../docs/DEVELOPMENT.md) lists them.
3. Keep the change small and say in the description what you tested and how.

## Rules

- **Synthetic data only.** Tests and fixtures never contain a real person's history, chats, names or screenshots.
- **Tests never touch the real store.** No test or build reads the keychain item or the history of the Mac it runs on, and none puts a window on the user's screen. Use the offscreen panels and temporary stores the existing tests use.
- **No new network use.** Recall talks to the network only to check for updates and fetch its ranking model. Model calls go through the user's own Claude Code or Codex command line, with every tool off, no MCP servers, no saved session and none of the user's instruction files. Text on screen is untrusted input. The checks that prove this have to keep passing.
- **Privacy filters stay on.** Excluded apps and sites, password fields and paused time are never recorded. A window recognised as private can stay in the history on the Mac, but never reaches an agent or a model. A change that weakens that needs a very good reason in the description.
- **Never stop processes by name.** Whoever runs your test may have Recall installed, with several `Recall --mcp` processes for their own agents.
- **Comments.** "He" in a comment is the person who uses Recall. New comments can say "the user".
- **Recall never sends.** It may insert text into a field. It never presses Send, and submits a prompt only where the user turned on “Press Return for me” for that app, after a countdown any key cancels.

## Reporting a bug

Open an issue with the build number (shown in **Settings**), your macOS version, the app you were typing in and what you expected. Don't paste your history or screenshots of private content.

Security problems go through [SECURITY.md](SECURITY.md) instead.
