# Privacy

Athren Recall records what you do on your Mac so that you and your agents can find it again. This page says what it records, where it keeps it, and exactly what leaves the Mac and when. Where a name in `code` follows a statement, that is the code that enforces it; [ARCHITECTURE.md](ARCHITECTURE.md) has the full map.

## In short

- Your history is stored only on this Mac, in a SQLCipher database whose key is in your login Keychain. Screenshots used in references are separate files.
- Recall checks for app updates and downloads its ranking model. Model requests use your own Codex or Claude Code login.
- Right Option can send the visible exchange to your draft provider. With **Prepare replies before I tap** on (off by default), Recall sends it before you tap when a chat, mail or post you open, or a Claude Code window in front of you, waits for your answer, in the WhatsApp app also after your own last message, and each time with the words you are typing there. Connected agents can fetch history, and references travel with prompts you send. Optional page review shares a draft and candidate metadata. About you uses Claude Code automatically when installed.
- Pause stops all of it, except app updates: Recall still checks for them, downloads them and installs them. Forget, exclusions and Clear delete what you choose.

## What is recorded

Nothing about you is recorded, imported or sent before the button on the first setup screen. Most rows have a switch in Settings → Sources. Replies and uncertain references are under Settings → Prompting. Defaults are as installed.

| What | Details | Default |
|---|---|---|
| Apps and windows | App name, window title, time and clicks, and a control you point at when it becomes a reference | On |
| Browser tabs | URL and title of the active tab. Chromium browsers through Automation, others through Accessibility. | On |
| Visible text | Text on screen in windows and pages; chat panes message by message (WhatsApp, Messages, Slack, Telegram, Signal, Discord, Teams, LinkedIn and X messages and other chat apps and sites); webmail pages (Gmail, Outlook, Proton, Yahoo). Turning it off deletes the excerpts already stored. | On |
| Text you select | The selection and where it was | On |
| Reference screenshots | An image of a visited page or app window, kept in memory for three minutes, saved to disk only when it becomes part of a reference | On |
| Prompt history | Your prompts from Claude Code's and Codex's own history files, and drafts written with Recall. Agents' replies are not read from these files. What an agent app or web chat shows on screen counts as visible text; the text of terminals is not stored. | On |
| Webmail history | Links and titles of webmail pages from your Chrome history. The title of an opened mail is often its subject. No inbox sync. | On |
| Chrome history, Safari history | Visited page titles and links from the browsers' history files | Off |
| Wispr Flow calls | Meeting titles, people and summaries, read on demand and never put in Recall's database. For the read, Recall makes a plain copy of Wispr Flow's database in its own folder and deletes it at once. | On |
| Local Git projects | Code patterns from Git folders you choose, read from Git's object database. | On |
| Learned memories | Lines in your own prompts such as "we decided…", proposed as memories. Used only after you endorse them. | On |
| Visual clips | A short crop around one control when you press Control Shift V | Off |
| Dictation | Hold Control Shift Space; speech is recognized on the Mac. The text is kept when Prompt history is on, the audio is not. | Used when you hold the key |
| Your writing style | Up to 60 of your own sent messages and up to 20 edits you made to drafts, per platform, for replies. In Gmail only what stands under your own address in the open thread, on X only posts under your own handle; other mail apps teach Recall nothing. The last 60 fingerprints, without text, of drafts that went into a chat, mail or post (one or two for each draft), so that they are not taken for your writing. Deleted when you turn "Write replies with Right Option" off. | On |
| About you | A short profile text. See below. | Always; edit or empty it in Settings → About you |

Read on this Mac and not stored: the picture of a terminal that gives no text (cmux, Warp), and, when a draft asks about another agent tab, Claude Code's and Codex's own session files of the last three days. For each import Recall copies Chrome's history file into its own folder and deletes the copy after the read.

While you type a prompt to an agent, Recall can offer the rest of a phrase you have written in at least three prompts. For that it reads your last 1,500 prompts from its own history, at most once an hour. The phrases stay in memory on this Mac, and one goes in only when you accept it. This works while "Write replies with Right Option" is on (`App/Phrases.swift`).

### What is never recorded

- What is on screen while Recall is paused or the screen is locked. Paused intervals are kept, and nothing you did inside one is imported later (`Core/store.rs`). A chat message that came in during a pause is stored when it is on screen later. Prompts and browser history from a time when the screen was locked are still imported.
- What is in a password field. The page around one is kept, with its title and link. While the caret is in one, chats and drafts are not read either.
- Excluded apps and sites (Settings → Privacy → Exclusions). Adding an exclusion also forgets matching items already stored, pinned ones included. Your own messages that Recall learned from for replies stay until you turn off "Write replies with Right Option" or clear history. In browsers other than Chromium ones, a page whose address cannot be read is stored with its title.
- Recall's own windows and Wispr Flow's dictation pop-up.
- Password-reset and account-recovery links whose address says so in English, such as `/reset-password`, and `javascript:`, `data:`, `blob:` and `vbscript:` URLs (`recovery_url`, `clean_url` in `Core/privacy.rs`).

### What is scrubbed on the way in

Every title, text and link of an item passes `prepare` and `scrub` in `Core/privacy.rs` before it is stored. Writing samples that look secret are dropped. About you is stored as you type it.

- Strings that look like secrets become `[redacted]` and are gone for good: private keys, bearer tokens, API keys with known prefixes (`sk-`, `ghp_`, `github_pat_`, `xox…-`, `glpat-`, `AIza`, `AKIA`, `hf_`, JWTs), `password=` style values, 13 to 18 digit numbers, long hex strings, links other than web links with a user and password, and a value with letters and digits that stands with the name of a password, code, key or token ("het wachtwoord is …", "Kennwort · …", or the message after a question about it). The names are English, Dutch, German, French and Spanish.
- A plain word or a number that stands with such a name ("Wachtwoord: …", "mijn pincode is …") stays in your history on this Mac and is held back when something reads it: agents, replies, page review and references (`told` in `Core/privacy.rs`; the made-up lines it is tested on are in `Tests/Secrets.json`). It can be missed when nothing ties it to its name. The numbers of customs work are never taken for a secret: goods, tariff and procedure codes, MRN, EORI and LRN, invoices, containers and the PIN of a container or parcel.
- A chat message that names a password, passcode or one-time code in English, gives a sign-in code, or is meant to be viewed once, is kept without its words: `sam 14:52: [not saved]` in WhatsApp and LinkedIn, left out in other chat apps (`ChatBubble` in `App/Passages.swift`).
- A sign-in or verification code that is on screen in a mail or page is not kept. It counts as one when it stands in the same line as words about signing in or confirming a person, or alone in one of the next two; those lines become `Security code [not saved]`, the code goes from the rest of the page and from the title too, and no picture is kept. The rest of the page stays. Numbers after goods, customs, tracking, place, paper or software words are never taken for a code. A short mail that is only about signing in is judged by its number alone. The words are English, Dutch and German, so a code in another form or language can be missed (`App/SignInCode.swift`; the made-up mails it is tested on are in `Tests/MailSets.swift`). A page that only talks about codes is kept as it is, and lines that do so in English are withheld from agents (`safe` in `Core/privacy.rs`). Titles that come from browser history follow only the rules above. A click on the page or text you select there is kept as elsewhere.
- Links lose their user and password, and query strings or fragments that carry keys, tokens, tickets, passwords, codes, signatures or sessions. A link to an excluded site becomes `[private link]`.
- Titles are cut at 240 characters, text at 8,192.

### Private windows

The tab reader for Chrome, Brave, Edge, Vivaldi and Chromium skips incognito tabs. Other windows, also those of Arc, Dia and Opera, titled as private (Incognito, InPrivate, Private Browsing, Brave's "(Private)", and the Dutch, German, Spanish and French names) are recorded on this Mac like ordinary windows and show in Activity. They never leave it: agents, page review, About you and reply drafting all skip them. The title is what says so: a private window without such words in it counts as an ordinary one (`private_window` in `Core/privacy.rs`, `hidden` in `Core/collection.rs`).

## Where it is stored

| Location | What | Protection |
|---|---|---|
| `~/Library/Application Support/Athren Recall/Memory.sqlite` (and its `-wal`, `-shm` files) | All history, most settings, About you, writing style | SQLCipher encryption. Folder `0700`, excluded from Time Machine. |
| `~/Library/Preferences/nl.athren.recall.plist` | Appearance, sounds, draft provider, setup state | No history |
| Login Keychain, generic password, service `nl.athren.recall` (`nl.spool.mac` if you installed the first version), account `local-index-v1` | The 32-byte encryption key | In the login keychain, which opens when you log in. Never synced to iCloud |
| `~/Library/Application Support/Athren Recall/Models/` | The ranking model | Public model files, no personal data |
| `~/Library/Caches/RecallRank/` | The same model as macOS compiled it. Copies of a replaced model are removed. | No personal data |
| `~/Library/Application Support/Athren Recall/Connections/` | Which agents are connected | No history |
| `~/Library/Application Support/Athren Recall/agent.sock` | The socket agents talk to | `0600`, only your user |
| `~/Library/Caches/nl.athren.recall/shots/` | JPEG screenshots that were used in references | Not encrypted. Folder `0700`. Deleted after seven days, or sooner when you keep less than seven days of activity (Recall checks at least every hour while it runs), when you turn Reference screenshots off, or when you clear history. |
| `~/Library/Caches/nl.athren.recall/update/` | A downloaded update, until it is installed | Only the app, no personal data |
| `Sign in to Claude Code.command` or `Sign in to Codex.command` in your temporary folder | A script that opens the tool's own sign-in in Terminal, written when you click "Sign in". Recall does not delete it. | `0700`. It holds the path of the tool, no login |
| The unified log (`subsystem == "nl.athren.recall"`) | Counts, times, error messages and the names of apps you open, also excluded apps and while Recall is paused | Never text you typed or read |

The key never leaves the Keychain except into Recall's own memory. Agents and the prompt hook never receive it: they ask the running app (`App/AgentChannel.swift`). The folder is excluded from Time Machine, so history does not come back from a backup.

## How long it is kept

Settings → Privacy → Keep unpinned activity: 1, 7, 14, 30, 90, 180 or 365 days. The default is 30. Older items are deleted, except items you pinned, library items from your Git projects and prompts behind a memory you endorsed. A chat counts from its last message, so its first lines can stay up to twice as long. Writing style and About you have no time limit. Recall cleans up while it runs, also while it is paused. Choosing a shorter period deletes the older items at once. Age goes by the time that has really passed, so a clock set ahead cannot erase your history: when the clock is ahead of the Mac's own counter, or the Mac was off for more than two days, what became too old in between is deleted after a day of running (`clean_time` in `Core/store.rs`). After some days away it takes a while before all that became too old is gone: it goes in short steps, so Recall can go on recording. When the history takes more than 500 MB, the oldest screen items go before their days are over, but never one of the newest 75,000, and Settings → Privacy says from when it is complete. At most 80 unpinned visual clips stay (`trim`, `expire` in `Core/store.rs`).

## What leaves the Mac

### Viewing screenshots

Open Activity with **⌃⇧L** and select **Screenshots**. Saved images appear beside their original visits in the log. Screenshots opens on today unless you already chose a date, hour or session. Choose **All dates** in the calendar to see older images. Select a visit for a larger preview. Viewing an image does not save a temporary frame or extend its lifetime. Forgetting the visit removes its image.

Older versions saved images without proof of which visit they belonged to. Under **All activity → Screenshots → Unlinked screenshots**, browse dated thumbnails and click one for a larger view. Recall leaves these images out of visit previews, drafts and agent results. The seven-day limit still applies. Changing exclusions removes unlinked images because Recall cannot check which app or site they came from.

### Replies on right Option

When you tap right Option in a text field (or the key you chose in Settings → Prompting), Recall writes one reply and types it at the caret. It never presses Send. Code: `App/ReplySuggester.swift`, `App/Replies.swift`, `App/ReplyField.swift`.

If a clipboard item is marked private, Recall checks the marker before reading any item data and leaves the clipboard alone. Supported mail and chat boxes, including WhatsApp for Mac, can receive a Right Option draft as a single text edit. The same applies to a verified Codex or Claude Code terminal prompt. Chat and terminal drafts must fit on one line. If Recall cannot verify the destination, it stops without typing.

Under Settings → Prompting → Drafts, choose Claude Code (default) or Codex. With **Switch at usage limit** off, only the selected provider receives your draft. Turn it on to allow the other tool to take over. One tool is the current writer, Claude Code to begin with, and only that one receives a draft. At its confirmed usage limit or sign-out, or when it is not installed, the other tool gets the same draft. Codex then stays the writer until Claude Code's limit is over, including after a restart: from the time Claude Code gave with its refusal, the next tap or prepared reply goes to Claude Code again. When it gave no time, or is signed out, Recall asks Claude Code at most once an hour whether it answers, with one fixed line and nothing of yours in it (sent again once when Claude Code stays silent), and your taps go to Codex until it does. It asks the same after an update from build 61 or older that finds Codex as the current writer, because those builds did not record whether you had picked it. After Codex's own limit or sign-out Claude Code is the writer again. Codex that you pick while Claude Code can write stays until its own limit or sign-out. Codex that you choose while Claude Code is at its limit, with **Codex for now** in the notch, setup or Settings, or under **Draft provider**, only stands in: your drafts go to Codex until that limit is over and to Claude Code after it. This turns **Switch at usage limit** on, so at a later limit Codex takes over without asking. To stay with Codex alone, turn that switch off while Codex writes. A slow, empty or failed answer never reaches the other provider. Before a handover Recall checks that the conversation is still current. Both OpenAI and Anthropic may receive a draft and count it toward your plan. When an answer cannot go in, Recall asks the same provider once more, with the same conversation and what was wrong. That happens in every kind of box, also for a reply prepared before you tap. It counts for an answer that is empty, has words outside the reply, is a refusal, is too long, is about the draft itself, holds something private or is no message (`ReplyPrompt.Fault` in `App/Replies.swift`). When the answer is empty and so is the box, a chat, mail or post can get a short line of Recall's own instead, without a second request. When the second answer cannot go in either, nothing is written, or a short question of Recall's own in an empty agent prompt. An error from the provider or a failed paste stops the request. A blank new conversation can use a local greeting. In a prompt to a coding agent, words about passwords, keys and logins are sent like any other. A recognised value (a private key, `DB_PASSWORD=…`, a known key format, a login in a link, a recovery phrase, a one-time code) keeps the whole piece it stands in on this Mac: your request, or one thing Claude said or ran with its output. Long hashes and numbers of 13 to 18 digits, such as card numbers, are replaced by `[redacted]`. A Dutch IBAN is not. A value in a form Recall does not recognise can be sent. When nothing of the last exchange is left, your typed start is continued on its own, and an empty prompt gets a local question. If your typed start holds a value itself, nothing is sent.

What is sent:

- The conversation on screen above the box, read at the moment you tap (or before it, see below): up to 6,000 characters, newest kept, each line marked as yours, theirs or unattributed. Lines that look like a password, key or token are left out.
- Up to 1,500 characters below the box, such as a quoted email. LinkedIn omits this area to keep neighboring conversations out.
- What you already typed in the box: the last 1,000 characters. In a mail also what stands behind the caret, such as your signature or the mail you are answering: up to 1,500 characters.
- The app name and the window title, unless the title looks sensitive.
- Your About you text, up to 800 characters. It starts with your name from macOS and your email address, unless you took them out.
- Your style on that platform: measured habits, up to 12 of your own recent messages there, and up to 4 recent drafts with what you sent instead.
- When you tap again to redo: the previous draft, so the next one differs.
- In an agent's prompt box: the visible exchange (in a terminal up to 6,000 characters for Claude Code, of which 4,000 of its last answer, and 2,400 for Codex) and writing samples from recent prompts in that project when prompt history is enabled.

Claude Code runs in an empty private folder with `--safe-mode --restricted --strict-mcp-config --tools "" --no-session-persistence`, so no CLAUDE.md, hooks, plugins, MCP servers or settings files are loaded, and the session is cleared after each answer (`ClaudeSession` in `App/AskClaude.swift`). For Codex, `App/CodexReply.swift` starts a fresh app-server and requests an ephemeral thread with no tools. The conversation is withheld unless the server confirms isolation, an ephemeral thread and an empty list of instruction sources.

With Codex selected, Recall may start the CLI and prepare an empty thread before you press the shortcut. No conversation, writing samples or profile go into that thread until you ask for a draft. It handles one request. Recall discards an unused thread after three minutes, on lock, on pause, when you clear history or when you change writers.

**Prepare replies before I tap** (Settings → Prompting → Drafts) is off unless you turn it on. Setup asks once, with no answer chosen for you. While it is off, no conversation is sent before you tap. While it is on:

- A click or a key that leaves the caret in a reply box of a chat, mail or post sends what is listed above to Claude Code at once, so the reply is ready when you tap. This also happens when you switch to the WhatsApp app or a browser with such a box ready to type in, and in the WhatsApp app when a new message arrives in the chat in front of you or you stop after scrolling down in it. **Each time you pause for more than half a second while typing in such a box, it happens again with the words so far**, also when you never send them.
- When Claude Code finishes in the terminal window in front of you (its mark in the window title tells), the exchange on screen goes to a separate Claude Code session the same way. This also happens when you switch to such a window. **Each time you pause for more than half a second while typing a prompt there, the words so far go with it**, also when you never send that prompt. Words already in the prompt also go with it when Claude finishes, and when you switch to that window or click in it. A prompt in which Recall recognises a password, key or token is not sent. While Claude is still working, this happens when you come to its window, click in it or pause while typing there, not right after you sent a prompt. Codex and other agents' prompts are never prepared.
- All of this happens whether you tap afterwards or not, and each one counts toward your plan.
- In a chat outside the WhatsApp app, Recall does this only when the last message is from someone else. In the WhatsApp app it also prepares what could come after your own last message. In Slack and Discord Recall often cannot tell who wrote what, and then nothing is prepared. In direct messages on X nothing is prepared. A post counts as someone else's, and so does a mail unless Gmail shows that you sent it. In Claude Code it also happens while your own request is last and Claude is working.
- Nothing is prepared in a chat with a line that looks like a password, key, card number or code, in a private browser window or an excluded app or site, in Low Power Mode, in Low Data Mode, on a phone's hotspot or another metered network, while paused, or while the screen is locked. A hotspot is the one exception you can make, with **Prepare replies on a phone hotspot** (off unless you turn it on): each request then sends about 5 kB of text for an ordinary chat and up to about 20 kB for a long one (more in scripts that take several bytes a letter), beside what the connection itself needs. One reply can take more than one request: the same text goes out again when Claude Code stays silent for four seconds or breaks off, and once more when its answer cannot go in. Low Data Mode always stops it.
- A chat or prompt has at most one prepared reply at a time, and one more for the words you have typed. When that one was used, expired or was dropped, the next look can prepare another. In a mail, a post or a web chat, after you used one, an empty box gets another only when something new was written there. At most 240 replies are asked for in an hour, not counting a second request for the same one, and the last 60 of those are never for a pause in your typing. After a usage limit or a sign-out Recall prepares nothing until your next tap, until the end of the limit when Claude Code gave one, or until Claude Code answers the hourly question described above. When Claude does not answer in four seconds it is asked once more, or a reply that waits for another chat goes first. Only Claude Code prepares replies: while Codex is the current writer, nothing is sent before a tap.
- At most ten drafts stay in memory, for half an hour at most (one minute when Claude was still working), and nothing shows them. Recall drops one when it sees that you answered or that the conversation went on, and all of them when you change a setting, pause, clear history, lock the screen or quit. A tap uses one only in the same chat or prompt, with the same newest messages and the same text in the box, or when you have typed the beginning of that reply since. While Claude is still working, its output may have grown. To tell older messages from new ones, Recall keeps fingerprints without text in memory until it quits.

Code: `App/ReplyAhead.swift`.

When Claude Code has not answered four seconds after a tap, Recall ends that process and sends the same request once more to a new one.

**What becomes of drafts.** Recall counts how many drafts you sent as they were, sent changed, or deleted, in WhatsApp for Mac and in Claude Code or Codex in a terminal (not inside tmux). Other apps do not show Recall enough to be sure. To tell, it compares the draft with your message on screen, or with the prompt as it stands when you press Return. Only the numbers are kept, in the encrypted database beside your writing style. Settings → Prompting → Drafts shows them. Clear and turning replies off delete them.

Nothing is read or sent in a private browser window, an excluded app or site, a password field, a search field, while paused, or while the screen is locked. When Recall can’t find a field or a writer, it shows a short status in the dock. The setup sample is a fixed message with a fixed reply: nothing is read, sent or saved, and no model is called. While setup or Settings is open, Recall asks `claude auth status --json` on this Mac whether Claude Code is signed in. Only yes or no is used. "Sign in" opens Claude Code's or Codex's own sign-in in Terminal. Turn replies off with Settings → Prompting → "Write replies with Right Option".

### References you insert

When you accept a match with Tab Tab (or turn on "Insert strong matches on their own"), Recall adds a block to your prompt. Right Option in an agent's prompt adds strong matches too, unless "Attach recent links as I type" is off. The block is "The following are references:", then up to four numbered lines with a title and a link, or a time and a short excerpt (up to 160 characters). In Claude Code, Codex and chat apps a saved screenshot is added to your prompt; some prompts get the path to the file, or both. A chat reference carries only the quoted excerpt (up to 320 characters), the app or site and the time, never the chat's title or link. Mail, chats, banking, payment, login and account pages get no screenshot when Recall knows the site or the address says so in English (`Draft.permitsImage` in `App/Resolve.swift`). The block is part of your prompt: when you send it, your agent sends it, and an agent with file access may open the screenshot. Recall does not press Send unless you turned on "Press Return for me 3 s after adding links" for that destination.

### Agents over MCP

Agents read your history through the `recall` MCP server (`App/Agents.swift`). Whatever they read can enter their model's context and go to that model's provider.

**Access turns on at setup.** After you agreed on the first setup screen and Recall has Accessibility, it connects the clients it finds (Claude Code, Codex, Claude Desktop, Cursor, VS Code) and turns on read-only agent access for every project, endorsed memories and your prompts, and memory proposals. Recall finds Claude Code and Codex in the folders where they are usually installed, and uses only the line with npm's own folder (`prefix`) from `~/.npmrc`. Switch off "AI apps can look things up" under "What stays, what goes" on that screen to connect none. Opened from Downloads it connects nothing until it runs from Applications. Settings → Agent access shows each client; Disconnect removes it, with the copy Recall kept of that client's settings, and "Read-only agent access" off stops all lookups by agents. The optional prompt hook has its own switch.

While access is on and Recall is not paused, agents can read (`agent`, `reads`, `open` in `Core/collection.rs`):

- Everything recorded from the screen and browsers (pages, apps, chats, mail, posts), from whatever folder the agent runs in.
- In the agent's own project folder: your Claude Code and Codex prompts from that project and your endorsed memories (with "Memories I approved and my prompts" on), and items you shared. With "Allow reuse across projects" on (off by default), from every project.
- Your About you text, through `about_me`.

How much they get at once:

- `search_recall` returns up to six hits with titles, apps, sites, links, times and the name of the project folder. Chats and mail from the apps and sites Recall knows carry no words of the message: only the title (for a mail often its subject), where and when. Everything else carries an excerpt of up to 240 characters.
- `fetch_recall` returns one item's text, up to 8,000 characters, chats and mail included. It works only for an id from one of the session's last six searches or timelines, and not after access changed, Recall was paused or a lookup was refused in between.
- `recent_activity` returns up to 24 rows of titles, links and times for a time window of at most a day, no text. For two to seven days it returns, per day, the first and last time, up to six app names, six sites and eight titles, each with its time, app, link and project folder. For one of your prompts the title is its first line.

Agents never see:

- Pages where you pay, bank or sign in to the government: iDEAL, Wero, Tikkie, PayPal, the common banks, DigiD and a shop's own checkout (`money_page` in `Core/privacy.rs`). They stay in your Activity. It goes by the address of the page. A bank or shop that is not on the list can be missed: exclude it in Settings → Privacy.
- Private-window titles, excluded apps and sites (including items recorded before you excluded them), forgotten items, items past retention, rejected items, calls and visual clips.
- Anything while Recall is paused, or while agent access is off (the prompt hook has its own switch). A locked screen does not stop them.
- Lines that look like passwords, keys, tokens or prompt injection; these are removed from titles, excerpts and fetched text. A page is one line, so a page with one such thing on it, or only the word "password", stays back whole. When it opens an item, the agent is told that something was withheld. Today's rules count, also for what an earlier version stored (`safe` in `Core/privacy.rs`).
- Memory proposals you have not endorsed. Agents can only propose (`save_recall_memory`, when "Agents can propose memories" is on); a proposal waits in Memory until you endorse it.
- The database file or the key.

Agent access is a setting, not a per-program permission. The socket accepts any process running as your macOS user, and such a process can search, fetch and page through everything agents may read, without the MCP server's per-session limits. The id in the Claude Code and Codex registrations lets you revoke that client at once; it does not prove which program is calling. Claude Desktop, Cursor and VS Code have no id: after Disconnect, restart that app. Pause Recall, or turn agent access off, when you run software you do not trust.

The optional prompt hook (Settings → Agent access → Terminal prompts, never installed automatically) adds up to three items you shared to a Claude Code or Codex prompt when you send it.

### Uncertain references

Settings → Prompting → Drafts → Uncertain references starts on **Local only**. Selecting **Codex** or **Claude Code** lets that provider review uncertain pages after a pause in an agent prompt. This choice is independent of Right Option. Earlier permission for Claude Code covers only Claude Code. If the chosen reviewer is unavailable, Recall keeps the local result.

The reviewer receives up to 2,000 characters of the draft, the local date and time, and each eligible page's title, link without query or fragment, source app or browser history label, and age. Page bodies and screenshots stay out of this request. Recall skips mail, chat, banking, payment, login and account pages when it knows the site or the address says so in English, and always excluded sites and private windows. It checks for secrets in the draft before sending. A suggestion from the reviewer requires confirmation before insertion (`App/AskClaude.swift`, `App/CodexReply.swift`).

### About you

About you is the short profile that replies and agents read. It starts as your full name from macOS and your email address: the one in your Git settings, else the one your webmail tabs show most. While Claude Code is installed and Recall is not paused, Recall looks at local history at launch, every hour, a minute after a look that a changed setting cut off, and when you open Settings → About you, and may add or refresh fact lines (`App/Profile.swift`). For that it sends Claude Haiku, through your Claude Code login, your current About you text, with your name and email address when they are in it, and the evidence for one topic: counted labels such as app names and time in front, known tool sites with visit counts, your email domain, project folder names, the languages of your prompts and simple measures of how you write them. Never page titles, messages or prompt text. Edit or empty it in Settings → About you; lines you write or change are never touched, and a fact you delete never comes back.

### Recall's own network requests

| Request | When | Sends |
|---|---|---|
| `latest.json` from the release store | At launch and every four hours | A plain HTTPS request without an identifier of ours. As with any download the host sees your IP address, and macOS adds the build of the app, the version of the system and your language. |
| The new app zip | When a newer build is published | The same |
| `models/Rerank-<sha256>.zip` (about 136 MB) | Once per model, and again when a download fails or the model does not load; not while paused or on a metered or Low Data network | The same |

Recall has no analytics, telemetry or crash reporting of its own. For Claude Code and client setup commands it sets `DISABLE_TELEMETRY`, `DISABLE_ERROR_REPORTING`, `DISABLE_AUTOUPDATER` and `CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC`. For Codex drafting and review, Recall uses an ephemeral thread and checks that tools and user instructions are disabled. The provider handles each request through your own account.

### What stays on the Mac

The history database, its key, dictation audio and daily review counters stay on the Mac. Ranking runs locally. The same draft and some page metadata can be shared if you opt in to an uncertain reference review. A screenshot you attach to a prompt can reach the destination when you send it. Browsing saved screenshots in Activity makes no provider request.

## Your controls

| Control | Where | What it does |
|---|---|---|
| Pause | Menu bar → Pause capture, or Settings → Privacy | Stops capture, imports, agent access, reply drafting, About you updates and model downloads until you resume |
| Forget | Activity or Memory → an item → Forget… | Deletes the item and what was derived from it. A tombstone (an identifier or hash, not the text) keeps it from being imported again until a year after the item's own date. For an agent's memory proposal it holds the title. |
| Exclude an app or site | Settings → Privacy → Exclusions | Stops recording it and forgets what is already stored, pinned items included. Your writing samples stay. |
| Remember visible text | Menu bar or Settings → Sources | Off deletes stored excerpts from windows, chats and mail |
| Shorter retention | Settings → Privacy | Deletes older unpinned items at once |
| Agent access | Settings → Agent access | Turn read-only access off, Disconnect a client, stop memory proposals |
| Replies, page review | Settings → Prompting | Turning off "Write replies with Right Option" deletes your learned style. "Prepare replies before I tap" decides whether a chat or prompt can be sent before a tap. Choose "Local only" to stop external page review. |
| Clear local history | Settings → Privacy → Clear local history… | Deletes all items, pins, learned memories, clips, daily reviews, your writing style and cached screenshots. Nothing older is imported again. About you keeps the lines you wrote, and your name and email address. |

### Removing everything

Disconnect each client in Settings → Agent access first; that removes Recall's MCP entries and skill files. Remove the prompt hook under Terminal prompts there if you installed it. Then quit Recall and run:

```sh
rm -rf "/Applications/Athren Recall.app"
rm -rf "$HOME/Library/Application Support/Athren Recall" "$HOME/Library/Caches/nl.athren.recall" "$HOME/Library/Caches/RecallRank"
security delete-generic-password -s nl.athren.recall -a local-index-v1
defaults delete nl.athren.recall
```

If you installed the first version, also run `security delete-generic-password -s nl.spool.mac -a local-index-v1`.

If Recall is already gone, remove the agent entries by hand: `claude mcp remove --scope user recall`, `codex mcp remove recall`, the `recall` entry under `mcpServers` in Claude Desktop's, Cursor's or VS Code's MCP file, the `.recall-backup` copy beside that file (it can hold other servers' keys), the folders `~/.claude/skills/athren-recall` and `~/.agents/skills/athren-recall`, and the `--hook` command in `~/.claude/settings.json` or `~/.codex/hooks.json` if you installed it.
