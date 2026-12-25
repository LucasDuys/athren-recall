# Security

Recall reads what is on your screen and keeps it in an encrypted store, so a security bug here can expose someone's private history. Please report it privately.

## Reporting

Use [**Report a vulnerability**](https://github.com/LucasDuys/athren-recall/security/advisories/new) on the repository's Security tab. Include the build number shown in **Settings**, what you did and what you saw. You can also get the build number by running `"/Applications/Athren Recall.app/Contents/MacOS/Recall" --version`. Leave out private history and credentials.

Please don't open a public issue for a security problem. Fixes go into the newest build, and installed copies update themselves.

## What counts

- Anything that lets another app, website or agent read Recall's history without the user's consent, or read what the user excluded, paused, forgot or marked private.
- A way to make a model that drafts a reply or picks a reference read files, run commands or reach the network. Those calls run with tools off; a bypass is a bug.
- Getting the MCP server or the agent socket (`~/Library/Application Support/Athren Recall/agent.sock`) to write anything but a memory proposal and its own usage counters, or to return more than its tools describe.
- The updater installing a build that is not signed like the running copy, or one that fails its checksum.
- Text in a page or chat that makes Recall insert, send or approve something on its own.

A local process running as the same user can already read most of what that user can. Reports that rely only on that are out of scope unless Recall makes it easier.
