# Guide

How to install and use Athren Recall, what it keeps, its limits, and what to do when something does not work. [PRIVACY.md](PRIVACY.md) has everything about your data, [ARCHITECTURE.md](ARCHITECTURE.md) how it works.

## Install

You need a Mac with Apple silicon and macOS 26 or later. Drafts also need [Claude Code](https://docs.claude.com/en/docs/claude-code) or [Codex](https://github.com/openai/codex), installed and signed in with your own account. Each draft counts toward that plan. References and Activity work without either.

1. Download the ZIP from [athren.nl/athren-recall](https://athren.nl/athren-recall), or [build it yourself](#build-from-source). Double-click it to extract the app.
2. Drag **Athren Recall** into **Applications** and open it there, not from Downloads.
3. The app is not notarized by Apple, so macOS blocks the first open. Click **Done**, not **Move to Trash**. If you trust the download, go to **System Settings → Privacy & Security**, scroll down, click **Open Anyway** and confirm. [Apple explains the risk](https://support.apple.com/en-us/102445).
4. On the first screen, **What stays, what goes** shows a switch for each source. Click **Allow Accessibility** and switch Recall on. It needs this to read what is on your screen and to write in the box you type in.
5. Tap right Option in the sample chat, choose whether replies are prepared before you tap, and try it in your own app.

Recall asks for the rest when you need it: **Automation** for the tabs of a Chromium browser, **Screen Recording** for screenshots and for terminals that show no text, the microphone for dictation.

Once Accessibility is on, Recall also connects itself to Claude Code, Codex, Claude Desktop, Cursor and VS Code, whichever you have, so that they can search your history. A switch on the first screen turns this off.

## Use it

| Do this | What happens |
| --- | --- |
| Type a prompt that points at something you saw (“use the animation from that X post on the sidebar”) and pause | Recall shows the matches. **Tab Tab** adds them under your prompt as a numbered list of links. Works for Claude Code and Codex in Ghostty, Terminal, iTerm2 and cmux, and in the Codex app. |
| Tap **right Option** in WhatsApp, LinkedIn, X or Gmail | Recall drafts a reply to the conversation on screen, in the way you write there. Type a few words first to steer it. You press Send. |
| Tap **right Option** in an agent prompt | Recall continues your prompt from the conversation on screen. |
| Ask your agent “what was I reading about pricing yesterday?” | It searches Recall and answers with the pages, chats and prompts it found. |
| Hold **⌃⇧Space** and talk | Dictation on your Mac, inserted where you are typing. |
| **⌃⇧K** | Pick references yourself for the prompt you are in. |
| **⌃⇧L** | Open Activity, with everything Recall kept. |

Claude Code writes the drafts unless you choose Codex in **Settings → Prompting → Drafts**. The key can be changed there too.

**Doug** lives in the notch, or under the menu bar on screens without one. He shows what Recall found for your draft and how sure it is.

### Add an agent app or browser

In **Settings → Prompting → Additional apps**, choose **Add agent** or **Add browser** and select the installed Mac app. Changes apply immediately. Use **Remove** to forget a role or switch it. Removing a role keeps existing history. Privacy exclusions still apply.

- **Agent** enables reference suggestions in accessible prompt fields. Type a description and pause. Press Tab twice when a match appears. This does not grant MCP access.
- **Browser** reads the current page address through macOS Accessibility. Pages without a readable address are skipped. Private windows may be recorded. This does not import history or enable automation.

### For your agents

Recall runs a local MCP server: `search_recall`, `fetch_recall`, `recent_activity`, `about_me`, and `save_recall_memory`, which proposes a memory that waits for your approval. Setup connects it. To do it by hand:

```sh
claude mcp add --scope user recall -- "/Applications/Athren Recall.app/Contents/MacOS/Recall" --mcp
codex mcp add recall -- "/Applications/Athren Recall.app/Contents/MacOS/Recall" --mcp
```

Recall must be running for agents to get answers. **Settings → Agent access** shows each client and disconnects it.

## What it keeps

As installed, for 30 days: the names, titles and addresses of your apps, windows and tabs, the text on screen with your chats and mails, text you select, links and titles of webmail pages from your Chrome history, and your prompts from Claude Code’s and Codex’s own history files. Lines in your prompts such as “we decided…” become proposed memories. If you have Wispr Flow, Recall reads its call summaries when a draft asks for one, and does not store them. Chrome and Safari history are off until you turn them on.

Incognito tabs in Chrome, Brave, Edge, Vivaldi and Chromium are skipped. Other private windows, such as those of Safari, Firefox and Arc, are kept on your Mac like ordinary ones. They never go to an agent or a model when their title says that they are private.

Without a time limit it keeps up to 60 of your own sent messages for each platform, to learn how you write, and the About you note. The sources have switches, and you can exclude apps and sites. Nothing is kept before you agree on the first screen.

## Known limits

- Only Apple silicon and macOS 26.
- Not notarized, and signed with the maintainer’s own certificate instead of an Apple Developer ID. macOS asks for the keychain again after an update.
- Updates install themselves once the Mac has had no input for two minutes. The app accepts only a build signed with the same certificate as itself. There is no switch for this in Settings.
- While agent access is on, any program that runs as your macOS user can ask Recall for your history. Recall does not check which program is asking.
- Screenshots that were used in a reference are kept outside the encrypted database for up to seven days.
- Secrets are recognised in English, Dutch, German, French and Spanish, sign-in codes in English, Dutch and German. A secret in another form or language can be missed.
- Replies are made for WhatsApp, LinkedIn, X and Gmail. In Slack and Discord, Recall often cannot tell who wrote what.
- The ranking model is right often, not always. Look at the links before you send.
- Recall reads other apps by how they look to Accessibility. When one of them changes, a part can stop working until Recall follows.

**Is the download built from this code?** Build 62 on the site was made from this code just before it was prepared for publication. The differences are small: this repository leaves out what only its makers could use, such as an import for a tool of their own and defaults for their own projects, and the examples have other names. There is no reproducible build yet, so if you want to be sure what you run, build it yourself.

## Build from source

You need macOS 26 with the Xcode Command Line Tools (`xcode-select --install`). Full Xcode is not needed. The build uses the Cargo on your path or installs a private Rust toolchain in `.work/`.

```sh
git clone https://github.com/LucasDuys/athren-recall.git
cd athren-recall
RECALL_LOCAL_SIGNING=1 Scripts/build.sh   # dist/Athren Recall.app and dist/Athren-Recall.zip
Scripts/check.sh                          # tests
```

`RECALL_LOCAL_SIGNING=1` creates a signing key for your Mac once, so that macOS keeps your permissions across rebuilds. The first time this takes some minutes extra. Without it, builds are signed ad hoc and macOS can ask again after each rebuild.

Your own build uses the same history and keychain item as an installed copy. It checks for updates at the store named by `RecallReleases` in `App/Info.plist`, but installs only a build signed with the same key as itself, so it is never replaced by someone else’s. Set `RecallReleases` to an empty string to turn off update checks and the model download.

[docs/DEVELOPMENT.md](DEVELOPMENT.md) covers the toolchain, every test mode and the optional VM lab. [docs/ARCHITECTURE.md](ARCHITECTURE.md) says where each part lives.

## Troubleshooting

| Problem | Fix |
| --- | --- |
| “Athren Recall can’t be opened” or “Apple could not verify…” | Try to open it once, then System Settings → Privacy & Security → **Open Anyway**. The button stays for about an hour. |
| The keychain asks again after an update | Click **Always Allow**. |
| Right Option does nothing | Check **Settings → Prompting → Drafts** and sign in to the tool selected there. Click in the reply box and keep the message visible. |
| Codex returns no draft | Check `codex --version`. Isolated drafting was verified with 0.179.0; 0.177.3 could not confirm isolation, and then nothing is sent. |
| Your agent says Recall has nothing | Check that Recall is running and not paused, then start a new agent session. |
| Accessibility is on but nothing is inserted | Remove Athren Recall from System Settings → Privacy & Security → Accessibility, add it again and turn it on. |
| “Not saving what you see”, and a warning triangle in the menu bar | The message says why, such as a full disk. Recall tries again every five seconds. |
| Tab Tab shows nothing | Recall offers references in agent prompts only, after a short pause, and only when your words point at something you saw. Use **⌃⇧K** to pick them yourself. |
