# Athren Recall

**Prompt engineering is dead and your claude.md is cope.**

![A prompt in Claude Code says "make it move like that tweet i saw yesterday about the flying keys". Tab is pressed twice and the link to that tweet is added. Later, right Option finishes a WhatsApp message and writes replies in Gmail and LinkedIn.](docs/demo.webp)

I dug into 7,065 of my prompts to Claude and Codex, and about 1 in 4 points at something outside the chat. So I built references on demand: you mention it, press Tab twice, and the link is in the prompt.

**[Get it for your Mac](https://athren.nl/athren-recall).** Apple silicon, macOS 26. macOS warns you the first time you open it: [what to click](docs/GUIDE.md#install).

It's open source, in Swift and Rust. You can read the code: [the app](App), [the core](Core).

## What it does

| | You | Recall |
| --- | --- | --- |
| **References** | type `make it move like that tweet i saw yesterday about the flying keys` and press Tab twice | puts the link to that tweet under your prompt, with a picture if you just saw it |
| **Replies** | get `can you do thursday at 3 instead?`, type `yeah i can do` and tap right Option | finishes it: `yeah i can do thursday at 3, no problem`. Works in WhatsApp, Gmail, LinkedIn and X. You press send |
| **Memory** | ask your agent `what was i reading about pricing yesterday?` | lets it look that up in your history, over MCP |

## Where it works

**Tested in every release:** Claude Code and Codex in Ghostty, Terminal, iTerm2 and cmux.

**Built in, but not in the full test:** the Codex, Claude, ChatGPT, Cursor, T3 Code, OpenCode, Grok and Grok Bot apps, and chatgpt.com, claude.ai, t3.chat, gemini.google.com and grok.com in Chrome, Brave, Edge, Vivaldi or Chromium.

**Using another Mac app?** In [Settings → Prompting → Additional apps](docs/GUIDE.md#add-an-agent-app-or-browser), choose an agent app or browser. Recall uses its bundle ID and remembers your choice. Browsers must expose the current page address through Accessibility.

**Contributing built-in support?**

- A website: add its host in [App/Input.swift, line 630](App/Input.swift#L630).
- A Mac app: add its name, in lower case, in [App/Accessibility.swift, line 80](App/Accessibility.swift#L80).
- Both: add it to `isAgent` in [App/Pointing.swift, line 100](App/Pointing.swift#L100) too, so Recall never offers its own window as a page you saw.

```diff
-  "gemini.google.com", "t3.chat"].contains(host))
+  "gemini.google.com", "t3.chat", "yours.com"].contains(host))
```

Its text box has to call itself something like prompt, message or ask. If it uses another word, add that word in [App/Input.swift, line 557](App/Input.swift#L557). Then [build it](#build-it-yourself), try it and say in the PR what you saw.

## Goldfish

I really liked Goldfish, and I assumed it runs on a similar primitive. I already had that primitive, so I built the replies on top of what I had.

## How it works

```mermaid
flowchart LR
    screen[Your screen] --> core[Encrypted history<br/>on your Mac]
    core -->|Tab Tab| link[Link in your prompt]
    core -->|right Option| draft[Reply from your<br/>Claude Code or Codex]
    core -->|MCP| agent[Memory for your agent]
```

It keeps the text and links on your screen in an encrypted database. When you stop typing, a small model on your Mac looks for the thing you mean. Your own Claude Code or Codex writes the replies, through your login, with its tools off. There is no account and no server of mine with your history. [Every part and its file](docs/ARCHITECTURE.md).

## What leaves your Mac

| When | What | To whom |
| --- | --- | --- |
| You tap right Option | The conversation on screen, what you typed, the app and window title, a short note about you that starts with your name and email address, and some of your earlier messages there | Claude Code or Codex, through your login |
| You turn on "Prepare replies before I tap" (**off** until you do) | The same, before you tap: when you open, click or come back to a chat, mail, post or Claude Code window, stop scrolling, get a message, and each time you pause while typing. Also when you never tap or send | Claude Code |
| You accept a reference, or right Option adds a sure one to an agent prompt | The title, the link and sometimes a picture of the page, or a line from a chat | The agent you are typing in |
| Your agent looks something up (**on** after setup, one switch turns it off) | Pages, chats, mails and prompts from your history, memories you approved, and that note about you with your name and email address | That agent and its model |
| About once an hour, when there is something new (**on** while Claude Code is installed) | That note about you, names of your apps and time in front, known sites with visit counts, project folders, your email domain, languages and how you write | Claude Haiku, through your login |
| You choose a reviewer for unsure references (**off** until you do) | Your draft, and titles and links of pages | Claude Code or Codex |
| At launch and every four hours | A check for updates, the new app when there is one, and the ranking model once | My release store. It sees what any download shows: your IP address, the app's build, your macOS version and language |

And on your Mac:

- Incognito tabs in Chrome, Brave, Edge, Vivaldi and Chromium are skipped. Private windows of other browsers, like Safari, Firefox and Arc, **are stored**. They don't go to an agent or a model when their title says they are private.
- Pictures of pages used in a reference are **not encrypted**. They are deleted after seven days.
- What looks like a password or a key is held back. That works by patterns and can miss one.
- Pause in the menu bar stops all of it, except updates. The log of your Mac still gets the names of apps you open, also of apps you excluded.

The long version, with the code behind each rule, and how to remove everything: [docs/PRIVACY.md](docs/PRIVACY.md).

## Known limits

- You must have opened the post. One you only scrolled past in your feed is not found.
- Say tweet or post. "That clip" often finds nothing on X.
- It can stay silent, or pick the wrong page. Look at the link before you send.
- While agents have access, any program that runs as you can ask Recall for your history.
- Apple has not notarized it.

More in [the guide](docs/GUIDE.md#known-limits).

## Build it yourself

```sh
git clone https://github.com/LucasDuys/athren-recall.git
cd athren-recall
Scripts/build.sh
```

It needs the Xcode Command Line Tools and fetches Rust by itself. The app is in `dist/`. It uses the same history as an installed Recall, so quit that one first. Run `Scripts/check.sh` before you open a PR: [how to contribute](.github/CONTRIBUTING.md).

Build 62 on the site was made just before I cleaned this up to publish it. This repo leaves out an import and some defaults that only worked for my own projects, and the examples have other names.

## Licence

[MIT](LICENSE). Fonts, icons and the model have [their own](docs/THIRD_PARTY.md). Found a security hole? [Tell me in private](.github/SECURITY.md).
