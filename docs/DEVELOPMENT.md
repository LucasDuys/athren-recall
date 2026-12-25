# Development

How to build Athren Recall from source, run your build, and check a change. [ARCHITECTURE.md](ARCHITECTURE.md) explains how the parts fit.

## Requirements

| Need | Why |
|---|---|
| A Mac with Apple silicon | Everything is built for `arm64-apple-macos26.0`. `Scripts/env.sh` refuses to bootstrap Rust on an Intel Mac. |
| macOS 26 or later | The deployment target and `LSMinimumSystemVersion` are 26.0. The app uses macOS 26 APIs such as `SpeechAnalyzer`. |
| Xcode Command Line Tools for macOS 26 | `swiftc`, the macOS 26 SDK, `codesign`, `strip`, `python3`. Full Xcode is not needed. Install with `xcode-select --install`. |
| Internet on the first build | To download Rust (if you have none) and the crates in `Cargo.lock`. |

Optional, only for some checks: the `claude` and `codex` CLIs on your `PATH`, `ffmpeg`, Ollama, [Tart](https://tart.run). The tables below say which check needs what.

## Layout

| Folder | What is in it |
|---|---|
| `App/` | The Swift app, one module. `Main.swift` is the entry point. |
| `Core/` | The Rust core (`Cargo.toml` at the root builds it as `librecall.a`). |
| `Scripts/` | Build, sign, check, release and helper sources. |
| `Tests/` | Swift test programs, Python harnesses and fixtures. `Tests/VM/` is the Tart lab. |
| `Resources/` | Fonts, icons, the reranker manifest `Rerank.json`, third-party licenses. Copied into the app bundle. |
| `.work/`, `target/`, `dist/` | Generated, ignored by Git. Toolchain and test binaries, Cargo output, built app. |

## Rust

Every script starts by sourcing `Scripts/env.sh`. It moves to the repository root, sets `umask 077` and `MACOSX_DEPLOYMENT_TARGET=26.0`, creates `.work/`, and picks a Rust toolchain:

- If `.work/cargo/bin/cargo` exists, or there is no `cargo` on your `PATH`, it uses a private toolchain in `.work/cargo` and `.work/rustup`. The first time, it downloads a fixed version of `rustup-init` for `aarch64-apple-darwin`, checks its SHA-256 (it deletes the file and stops on a mismatch), and installs Rust 1.100.1 with the minimal profile plus `rustfmt` and `clippy`. Your shell profile and `~/.cargo` are not touched.
- Otherwise it uses the `cargo` already on your `PATH`. The crate uses edition 2024, so that needs Rust 1.85 or later.

With your own toolchain, run `rustup component add rustfmt clippy` once for `Scripts/check.sh --lint`.

`env.sh` also defines the Swift compiler command lines that the other scripts reuse: the app links `target/release/librecall.a` through `App/Recall.h`.

## Build

```sh
Scripts/build.sh
```

It runs `cargo build --locked --release`, writes `ThirdParty.txt` from the exact `Cargo.lock` graph (`Scripts/notices.py`), renders the icon, compiles the app and the `RecallRank` helper with optimization and dead-code stripping, signs the bundle, verifies the signature and prints the version.

| Output | What it is |
|---|---|
| `dist/Athren Recall.app` | The app. A previous build there is moved into a `.work/build.*` folder first. |
| `dist/Athren-Recall.zip` | The same app zipped with `ditto`, as the updater expects. |
| `target/release/librecall.a` | The Rust core. |

### Signing

macOS ties Accessibility, Screen Recording, Automation and the Keychain item to the app's signature. `Scripts/sign.sh` (called by `build.sh`) picks one of three modes. It never changes system trust settings, Keychain entries or privacy grants.

| Mode | When | Result |
|---|---|---|
| Ad hoc | Default: no `RECALL_SIGNING_IDENTITY`, no local signing folder | Signed with `-`. Each rebuild is a new signature, so macOS asks for permissions again. Fine for a quick look or for tests. |
| Local signing | `RECALL_LOCAL_SIGNING=1 Scripts/build.sh` once; after that, every build while the folder exists | A self-signed code-signing certificate and key are created in `~/Library/Developer/Athren Recall/LocalSigning` (`0700`, ten years). The first run also builds `rcodesign` 0.29.0 into `.work/localsigner`, which takes a few minutes. The designated requirement is pinned to that certificate, so permissions survive rebuilds. Delete the folder to go back to ad hoc. |
| Your identity | `RECALL_SIGNING_IDENTITY="Developer ID Application: …" Scripts/build.sh` | `codesign` with that identity from your Keychain, hardened runtime and `App/Recall.entitlements`. Wins over the other two. |

All modes sign the helper as `nl.athren.recall.rank` and the app with the hardened runtime and its entitlements (Apple Events, audio input). The scripts do not notarize.

## Run your build

Only one copy of Athren Recall can run at a time. Quit the installed copy from its menu bar icon, then:

```sh
open "dist/Athren Recall.app"
```

Know this before you do:

- A development build uses the same data as an installed copy: `~/Library/Application Support/Athren Recall/` and the same Keychain item. There is no switch for a separate profile. When the signature differs from the copy that created the key, macOS asks whether this build may use the Keychain item.
- Setup asks for Accessibility only. Screen Recording and browser Automation come when they are needed. With ad hoc signing you grant them again after each rebuild; use local signing to keep them.
- After the first setup screen, with Accessibility, Recall connects the agent clients it finds (Claude Code, Codex, Claude Desktop, Cursor, VS Code) and writes their MCP settings. An install that already finished setup skips this. See "Automatic connection at install" in [ARCHITECTURE.md](ARCHITECTURE.md).
- Copies in `dist/` never update themselves. A copy you move elsewhere checks the store named by `RecallReleases` in `App/Info.plist` for updates, but installs only a build signed with the same certificate as itself, so it never takes an official build. Set `RecallReleases` to your own store, or to an empty string to turn off update checks and the model download.

Useful while it runs:

```sh
# Which permissions this build has
"dist/Athren Recall.app/Contents/MacOS/Recall" --self-check --access

# The app's log (counts and flags, never prompt text)
log stream --predicate 'subsystem == "nl.athren.recall"'

# Talk to the MCP server by hand; the tools answer only while the app runs
printf '%s\n' \
  '{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-06-18"}}' \
  '{"jsonrpc":"2.0","id":2,"method":"tools/list"}' \
  | "dist/Athren Recall.app/Contents/MacOS/Recall" --mcp
```

## Checks

`Scripts/check.sh` builds what a check needs and runs it. Swift tests are plain programs: each `Tests/*.swift` file with an `@main` is compiled together with the app sources into `.work/` and run. Rust tests live in `Core/tests.rs` and in each module.

"Host-safe" means the check uses in-memory or temporary stores, temporary home folders and fake CLIs. It does not read your history, open your Keychain, take over the screen or call a model.

### The core checks

| Command | What it checks | Needs | Host-safe |
|---|---|---|---|
| `Scripts/check.sh` | Rust unit tests (`cargo test --release --lib`), then the Swift suites: Git library discovery, visual clips, pointing, Ask Claude, replies, About you and auto-connect, and the app and hybrid tests | Nothing extra | Yes |
| `Scripts/check.sh --lint` | `cargo fmt --check`, `cargo clippy --all-targets -D warnings`, `git diff --check` | `rustfmt` and `clippy` (see Rust above) | Yes |
| `Scripts/check.sh --ui` | What you see: Doug's island, the Activity list and its filters, visits, wake from sleep, sounds, Undo of a reply, private context, screenshot revocation. Windows stay off screen. | Nothing extra | Yes |
| `Scripts/check.sh --replies` | Reply drafts: style, prompt, key gesture, thread layout, the dock card, fake CLIs | Nothing extra | Yes |
| `Scripts/reference-eval.sh` | Synthetic drafts through retrieval, review and composition. Checks topic, author, ambiguous matches and privacy with a fixed scorer. | Nothing extra | Yes, with no arguments |
| `Scripts/check.sh --codex-draft` | One draft through the installed Codex app-server and the production writer. Checks that the request has no tools or local instructions and leaves no session. | Codex CLI (verified with 0.179.0) | Yes, disposable home and local fake model under the same sandbox as `--mcp` |
| `Scripts/check.sh --mcp` | The MCP server through the real Claude Code and Codex CLIs: search then fetch, a client outside the project folder, a paused Recall, the prompt hook, the daily review counters | `claude` and `codex` on your `PATH` (and `node` for them). No login: both talk to a local fake model. | Yes. Runs under `sandbox-exec` with a throwaway home, network limited to the fake model, and reads of `~/.claude`, `~/.codex`, your Keychains and Recall's data folder denied. |
| `Scripts/check.sh --clients` | The prompt hook through both CLIs: what reaches the model for a shared item, a two-source question, an unrelated prompt, a prompt that already has references, a folder outside the project, a paused Recall | Same as `--mcp` | Yes, same sandbox |

Run the default check and `--lint` before every change. Run `--mcp` and `--clients` when you touch `App/Agents.swift`, `App/AgentChannel.swift`, `App/AgentConnections.swift`, `App/AutoConnect.swift` or `Core/collection.rs`.

### Writing a test

- Copy an existing one: a temporary store, a temporary home folder and a panel that stays off screen.
- A test that plays a CLI with a script calls `standIn(url)` (`Tests/Shared.swift`) before it measures. macOS scans a new script the first time it starts, and that takes time.
- A check that cannot run on this Mac at this moment ends with `notRun(...)`, never with a pass or a failure.
- Start the scripts in `Scripts/` directly. `source Scripts/env.sh` inside `bash -c` looks for the repository in the wrong place.

### Other modes

`Scripts/reference-eval.sh codex` and `Scripts/reference-eval.sh claude` each send four fictional examples through the selected account. These optional runs use your login and count toward its limits. They print the answers and latency without inserting text. Omit the argument for the local reference test.

| Command | What it checks | Needs or caveat |
|---|---|---|
| `--bench` | The default suite with more rounds in one timed part of the app tests | Host-safe |
| `--ask` | Optional Codex and Claude Code page review, consent, filtering and local fallback | Host-safe, fake CLIs |
| `--about` | About you and automatic agent connections | Host-safe, temporary homes, fake CLIs |
| `--sessions` | References to other agent tabs, earlier prompts, calls | Host-safe |
| `--controls`, `--large-controls` | Native controls in an off-screen panel | Host-safe |
| `--motion` | As `--controls`, then renders `dist/Previews/Header.mp4` | `ffmpeg` |
| `--preview [--setup \| --interaction \| --actions \| --popup]` | Renders previews to `dist/Previews/` | Host-safe. |
| `--ghost` | Ghost text latency against an off-screen field in another process | Host-safe |
| `--trace`, `--tab-timing` | In-process timing traces | Host-safe |
| `--updater` | Staging and verifying an update | `dist/Athren Recall.app` from `Scripts/build.sh` |
| `--terminal` | The installed CLIs' real terminal rendering | `claude`, `codex` |
| `--handoff` | As `--clients`, plus a spoken draft made with `say` | `claude`, `codex` |
| `--voice` | On-device speech recognition of a `say` recording | macOS speech model |
| `--memory-eval [mode]` | Agent memory questions over MCP on a synthetic store. `retrieval` (default) calls no model. | `codex` and `claude` modes use your real login; Claude Code needs `CLAUDE_CODE_OAUTH_TOKEN`. See `Tests/MemoryEval.py`. |
| `--reply-eval [args]` | Synthetic personas through the real reply writer, judged by a second model | Your Claude Code login; Ollama unless you pass `--local none`. See `Tests/ReplyEval.swift`. `--ahead` times replies prepared before the tap instead (60 requests). |
| `--model-store` | Installing the reranker into `.work/model-store` | The model zip in `.work/release/models/` (below) |
| `--rank`, `--rerank [fixture]`, `--describe` | The helper process, tokenizer and scores, "describe what you saw" cases | Run `--model-store` first, then prefix `RECALL_MODELS=.work/model-store` |
| `--endurance [seconds]` | An isolated encrypted index over time; default 259,200 s (three days) | Long |
| `--scale`, `--million` | Opt-in Rust stress probes | Long |

To get the published model for the model checks:

```sh
sha=$(plutil -extract sha256 raw Resources/Rerank.json)
mkdir -p .work/release/models
store=$(/usr/libexec/PlistBuddy -c "Print :RecallReleases" App/Info.plist)
curl -fL -o ".work/release/models/Rerank-$sha.zip" "$store/models/Rerank-$sha.zip"
Scripts/check.sh --model-store
RECALL_MODELS=.work/model-store Scripts/check.sh --rerank
```

### Other scripts

| Script | Purpose |
|---|---|
| `Scripts/scenarios.sh [development\|holdout\|all]` | Replays the scenario cases in `Tests/Scenarios/` and writes evidence to `.work/recall-scenarios.*` |
| `Scripts/desktop.sh` | Builds and runs `Tests/Desktop/Live.swift`, which activates real windows. Run it in the lab, not on a Mac you are using. |
| `Scripts/verify-package.sh` | Unpacks `dist/Athren-Recall.zip` and checks the bundle, helper and signatures |
| `Scripts/gate.sh <build>` | The full test of a signed build before a release: every check group, the lab scenes, the installed app, the updates. `python3 -B Tests/test_gate.py` tests its own rules. |
| `Scripts/upgrades.sh <build>` | Updates every public build from 51 on to `dist/` in a scratch folder, with the app's own updater |
| `Tests/fresh.sh` | The local picker on the frozen held-out set. Needs `RECALL_MODELS` pointing at an isolated model store. |

## The Tart lab (optional)

`Tests/VM/lab.sh` runs end-to-end tests in a headless macOS 26 guest under Tart: real Ghostty, Terminal, iTerm2 and cmux, real Claude Code and Codex CLIs against a loopback model, Chrome pages served locally, and the signed app. Nothing touches the host's screen, clipboard, Keychain or privacy settings.

It is heavy and not needed to contribute. It expects a prepared guest pair (`recall-lab` and `recall-lab-golden`, or `recall-lab-accept` and `recall-lab-accept-golden`) with a disposable admin user, the Tart guest agent, Python 3, the `~/.recall-lab-ready` marker and the macOS grants already given. The repository does not build that image for you. Keep at least 10 GB free. `Tests/VM/README.md` documents the suites; `Tests/VM/lab.sh doctor` checks a running guest.

The lab's host-only checks need no VM:

```sh
python3 -B Tests/VM/test_eval.py
python3 -B Tests/VM/test_receiver.py
python3 -B Tests/VM/test_transfer.py
python3 -B Tests/VM/test_lab.py
python3 -B Tests/test_gate.py
python3 -B Tests/test_upgrades.py
python3 -B Tests/test_model_copies.py
```

## Releasing (maintainers only)

Releases go to a public Vercel Blob store that installed copies poll. Contributors never need this.

1. Bump `CFBundleVersion` in `App/Info.plist`. A published build number never changes contents.
2. Build with the release signing identity. The updater accepts only builds signed like the installed copy.
3. Make sure `.work/release/models/Rerank-<sha256>.zip` matches `Resources/Rerank.json` (`Scripts/model.sh <folder> <select> <insert> <margin> <lone>` packages a new model and rewrites the manifest).
4. Put `BLOB_READ_WRITE_TOKEN` in `.work/release/.env.local` with `vercel env pull`.
5. Commit, run `Scripts/build.sh`, then the full test: `RECALL_VM=<test machine> Scripts/gate.sh <build>`. It takes about three hours, stops when `dist/` or the commit change, and goes on where it was when started again. `--status` shows the parts and their times, `--until 08:15` starts nothing that would end later, and part names run only those. `ghost` needs the Mac unlocked.
6. Run `Scripts/release.sh <build>`: it looks at every condition, the passed test first, and publishes nothing. With `--publish` it does.
7. Run `Scripts/verify-public.sh <build>`: the public files are the tested ones, and every older public build updates to them.

It uploads `Athren-Recall-<build>.zip`, the model zip if the store does not have it yet, `Athren-Recall.zip` for new users (the app plus `Scripts/How to install.txt`) and `latest.json`. Installed copies pick the build up within four hours.
