# Recall on a second Mac

The tests use a headless macOS guest. The Chrome pages, draft history, agent homes and test server belong to that guest. No real account or owner Keychain is needed. Leave the host free to work, lock or switch apps. A sleeping host will pause the guest.

## Test the signed app

The prepared guest pair is `recall-lab-accept` and `recall-lab-accept-golden`. Run from the repository root. Start with a signed application bundle or use `--build` for current sources.

```sh
export RECALL_VM=recall-lab-accept
Tests/VM/lab.sh eval --app 'dist/Athren Recall.app'
Tests/VM/lab.sh eval --app 'dist/Athren Recall.app' --suite matrix --seed 15 --repeat 2
Tests/VM/lab.sh eval --app 'dist/Athren Recall.app' --suite receiver
Tests/VM/lab.sh eval --app 'dist/Athren Recall.app' --hosts terminal --clients codex --trials retract edit copy retry retry-edit
```

The first command checks the Ghostty router typo, Tab and an irrelevant prompt in Claude Code and Codex. The matrix adds a one-second glance, a passive visit, Escape and a dictation-style paste across Ghostty, Apple Terminal, iTerm2 and cmux. Every insert waits for Tab Tab on the offer: `passive` requires the suggestion with nothing inserted and the draft unchanged, and the other inserting trials press Tab Tab once the offer is ready. `tab` first presses a single Tab. In Claude Code it must reach the app with nothing inserted. Codex sends an idle draft on Tab, so there Recall keeps a lone Tab from it: nothing sent, nothing inserted, the draft and offer unchanged. Then Tab Tab. For a fast regression run add e.g. `--hosts terminal --clients codex --trials glance`. A seed shuffles each cycle reproducibly. The guest keeps its history across trials, including earlier lookalike pages.

The ordinary suites never submit a draft. Only the receiver suite intentionally hands off a verified synthetic draft, after the no-send window, to the guest's isolated loopback provider. It checks the original words, exact links, visual identifiers in image bytes and image order. Codex may include its own clipboard wrappers. Claude Code may include temporary file descriptors containing a workspace name. Each such file must match the received bytes in order. The report counts those paths separately. Any path to a Recall file fails. Tab Tab requires a single verified paste from that action. A later automatic paste cannot make an earlier refusal pass.

The last command targets races. `retract` waits for a real proposal before typing a refusal. `edit` and `copy` interrupt just after the first chip. Both require the second paste to stop, one chip to remain and the user's edit or clipboard to survive. A missed interruption is a failure, even if both chips arrived correctly. Add `retry` to interrupt via the clipboard, wait with one image, then press the package’s Retry button and require exactly the missing image. For Codex CLI in Ghostty, Apple Terminal or iTerm2, use `--clients codex --trials undo` to require both chips, then press Undo and check that the original stays unchanged.

In `retry-edit`, the guest copies after the first image, waits for Retry, types a character in the same prompt and immediately presses that button. Only one chip may remain. The test checks the final edit, both links, clipboard, focus and action order. A missing press or an unreadable draft cannot pass.

Use `--suite retry-receiver` to check the actual images after a clipboard interruption. Like `--suite receiver`, this sends the verified synthetic draft only to the loopback fixture. The second image must appear after Retry and both image markers must arrive in source order. The ordinary `retry` and `retry-edit` trials leave the draft unsent.

Each invocation writes `run.json` and `report.md` under `.work/recall-evals/<run>/`. The report includes package and model digests, client versions, per-trial outcomes, CPU and successful timings measured from the last input. A zero cue time means the cue was already visible while typing. The harness stops on a safety failure, keeps unrun cases separate, and exits nonzero for an incomplete run. Repetitions on one machine are correlated. The intervals describe this sample only.

Use the same signed bundle for repeated runs. Another build may follow: installing it first removes the previous app, its history and its key from the guest. Use `Tests/VM/lab.sh reset` before that when you want to keep the previous machine as a stopped backup. Inspect the guest with `Tests/VM/lab.sh shot` if setup or a macOS permission reminder blocks testing. The runner checks grants without answering dialogs. It shuts down a guest it started unless you specify `--keep-running`. It leaves an already running guest up. A fresh clone and one guest per build keep account state, Keychain and caches separate from the owner's Mac.

Run `python3 -B Tests/VM/test_eval.py` and `python3 -B Tests/VM/test_receiver.py` for host-only scorer checks.
Run `python3 -B Tests/VM/test_transfer.py` on macOS to check interrupted copies, lost acknowledgements and hash failures. The tests use temporary files and need no running VM.

The cue times are upper bounds from the end of simulated typing. An observed cue during typing counts as zero. On screen-only terminals the observer continues checking the signed window every 16 ms while its own OCR is pending. This avoids charging long gaps in the test driver's text sampling to the app. A visible window does not authorize an action. Tab, Escape and edits still require an independent draft reading and the live control. Text and image times include the driver's own reading delay.

## Test individual components

From the repository on the Apple silicon Mac, run

```sh
Tests/VM/lab.sh up
Tests/VM/lab.sh run terminal typed append ghostty claude codex
Tests/VM/lab.sh run terminal typed late-window iterm claude codex
Tests/VM/lab.sh down
```

`Tests/VM/lab.sh run terminal typed fast ghostty iterm terminal claude codex` runs the in-process app at the signed-app matrix timing: Chrome starts just before a one-second glance per tab, then the matrix sentence is typed (add `paste` for the flow trial's single paste). It needs no app grant, so it still runs when a fresh guest has not yet approved a new build's screen capture. The guest log names each picture a visit did not keep (`picture N kept no early|settled frame: …`) and each one missing at insert.

The `late-window` source test withholds the real terminal's focused window during activation, then exposes it when typing starts without issuing any synthetic notification. The test must hit the withheld state and recover both source links, the original text and the two attachments. The packaged replay uses the real system timing.

Run `Tests/VM/lab.sh run terminal windows` with Chrome and Recall closed in the guest. The fixture verifies the mode of an incognito window independently, then opens a normal one beside it. It hit-tests the foreground button, the background button, the tab strip and a selected address. Only the normal page should reach the in-memory history, trail and pictures. Use `Tests/VM/lab.sh run terminal windows installed` with the signed app on Activity to check its search results as well. Both pages are temporary, synthetic and served on loopback.

To isolate a missed visit from a missing image, close the installed guest app and run `Tests/VM/lab.sh run terminal visits 12 300 1000 2000` in the running lab. The probe switches among three existing Chrome tabs in alternating order and waits each duration in milliseconds after confirming the foreground URL. It uses the real watcher, a separate in-memory database and an isolated image cache. No typing or pointing is required.

`visits full 12 300 1000 2000` does the same with Chrome in full screen, and first prints the frames of the window, of the page and of the window macOS lists: all three start at the same height. `visits cold 10` starts Chrome ten times and looks at each page for one second right after it opened.

Each `VISIT` reports index, requested dwell, page, time to confirm Chrome, matching row count, visit timestamp, database callback, image callback and independently decoded pixel marker. All four timings are milliseconds since the shortcut, with −1 for missing evidence. The two target pages have distinct random markers. The timetable is a distractor. The probe checks for missed or duplicate visits and missing or incorrect target images. It does not measure when the dashboard painted or whether the receiving client got a picture. Run the signed receiver suite separately.

To check that a picture shows the loaded page, close the installed guest app and run `Tests/VM/lab.sh run terminal settle 3`. Each round opens `slow.html` in a new tab, named differently per round as consecutive pages are in real browsing (two identical pages in one window share every word, so the app cannot tell the new tab from a stale paint and keeps no picture by design). It paints a grey skeleton for 1.5 s, then its content and the visual marker. After 4 s the last picture of that visit must decode the marker. A kept skeleton or a missing picture fails.

To check the installed dashboard, open the signed guest app on unfiltered Activity, expanded sidebar, Sessions view, scrolled to the top. Run `Tests/VM/lab.sh run terminal dashboard 12 300 1000 2000`. Keep the guest free of other windows. This places Recall beside Chrome and reads the leading row through the system Accessibility hit test while Chrome retains focus. Each `ACTIVITY` line records cycle, requested dwell, tab index, milliseconds from the shortcut to confirmed tab and milliseconds from the shortcut to a matching accessible row. A late or obscured row fails. This measures the displayed control, not a physical display refresh. No real accounts or host app data are used.

Run `Tests/VM/lab.sh run terminal dashboard history` from that same starting position to exercise automatic paging. The driver visits the timetable once, observes 54 switches between two other tabs, and uses the wheel to find the buried timetable beyond the first 48 events. It checks the reader's position during another switch, then scrolls back to the top and expects live updates to resume without a click.

The existing Tart VM is named `recall-lab`. The stopped `recall-lab-golden` is the fallback snapshot. `up` clones it when the working VM is missing. `reset` renames the working VM as a stopped backup before cloning. Keep at least 10 GB of free space after a clone and builds. Only use this with a disposable test user. The tests replace the contents of the guest's lab and fixture directories and close its test terminals.

The guest needs macOS 26, the Tart guest agent, a logged-in empty admin desktop, Python 3, the `~/.recall-lab-ready` marker, and the test user's grants for Accessibility, Screen Recording and Chrome Automation. The commands do not grant any of them. There is no shared clipboard, audio, USB, mounted home, or Internet route. Use `Tests/VM/lab.sh doctor` to check a running guest. The CLI installers reuse the verified local programs. In particular, keep the signed Claude Code app bundle intact. A standalone copy of its inner executable can have the correct digest but still fail with SIGKILL.

The local model archive comes from `.work/release/models/Rerank-<sha256>.zip` or `RECALL_MODEL_ZIP`. It must match Resources/Rerank.json. The VM receives it via the guest agent in size-checked chunks. It stays cached separately from each run's temporary store.

## Verify the signed app’s local agent connections

Run in a disposable guest with no logins or outbound route. Stage both signed CLIs before opening onboarding. Each link under the guest’s ~/.local/bin must resolve to the client under ~/tools/bin. An unrelated client stops setup.

~~~sh
export RECALL_VM=recall-lab-accept
Tests/VM/lab.sh up
Tests/VM/lab.sh run terminal --stage
Tests/VM/lab.sh sh mkdir -p /Users/admin/Projects/RecallDemo
~~~

Install the signed app. In the guest choose the empty RecallDemo folder in Agent access, select the two CLIs and connect. Check for Configured, then click Verify for one client and Copy prompt. Run its line below. Paste the guest clipboard into Word from reply and confirm. Repeat for the other client. Require two independent Connected · CLI labels. No test word should appear in saved evidence.

~~~sh
Tests/VM/lab.sh sh /opt/homebrew/bin/python3 -B /Users/admin/term/Verify.py codex
Tests/VM/lab.sh sh /opt/homebrew/bin/python3 -B /Users/admin/term/Verify.py claude
~~~

The loopback fixture directs the real CLI to search and fetch the temporary sample using the installed registration. It checks the reply against the fetched word and refuses unexpected context. This proves CLI transport only. Autonomous decisions, desktop apps and cloud access require separate trials.

## Test right Option in the lab

```sh
Tests/VM/lab.sh run terminal replies                      # reply boxes, prepared replies and 21 timed taps
Tests/VM/lab.sh run terminal claude-drafts                # the Claude Code prompt
Tests/VM/lab.sh run terminal claude-drafts ahead          # the same with replies prepared before the tap, 9 timed taps and more
Tests/VM/lab.sh run terminal claude-drafts ahead scrolled # one scene: every word must be in its name (also: tab, hint)
```

Three `ahead` scenes and two chats in `replies` move the screen between the finished turn and the tap: he scrolls up in Claude Code, its turn ends while he is in another tab, a hint above its box comes and goes, and he scrolls a long chat up and back or down to its newest message. Each scene fails when the screen did not move as it says. Then it proved nothing. A `SKIP` counts as not run in `Scripts/gate.sh`.

`Scripts/gate.sh <build>` runs all of this and the signed app tests in order, with a check of the guest with the public build before each part.

## Test message visibility

Use an unlocked, disposable guest with no running Recall instance.

```sh
export RECALL_VM=recall-lab-accept
Tests/VM/lab.sh up
Tests/VM/lab.sh run terminal scroll native 400 forward disjoint wheel
Tests/VM/lab.sh run terminal scroll web 400 reverse overlap keyboard pause
Tests/VM/lab.sh run terminal scroll native 400 forward overlap keyboard repeated
Tests/VM/lab.sh run terminal scroll web 400 forward disjoint wheel long
Tests/VM/lab.sh run terminal scroll matrix
```

The `repeated` overlap case uses seventeen identical short replies with an emoji and one distinct decision. Both directions must save the newly visible positions in batches of 6, 3, 3, 3 and 3. The decision must still be private and retrievable after reopening the encrypted store. The fixture supplies stable row identifiers. Real apps can recycle or omit these, so a completely indistinguishable view can still be missed.

The matrix starts a fresh process, encrypted history and synthetic conversation per trial. Each fixture records when it displayed each view. The long variant adds 160 hidden rows on either side of the exercise. The harness measures actual wheel, keyboard and drag input, checks the middle topic after reopening the database, and counts duplicates, unexpected rows and missed rows. It reports process CPU, interrupt wakeups, resident bytes and database growth including the write log. A VM can report zero hardware energy and write counters. Use file growth separately.

At 400 ms and slower a missed row fails the run. At 100 and 250 ms the hit counts report losses even on a successful exit. Foreign text, duplicates and failed controls always fail. The observer uses the app's capture code. A test-only URL classifies a loopback page in an isolated Chrome profile. Neither fixture establishes live WhatsApp coverage, real scroll inertia or performance of a release binary.

For the signed app, leave Activity open in the guest with app activity and visible text enabled. Run

    Tests/VM/lab.sh run terminal scroll native 400 forward disjoint keyboard long installed idle

This run waits until the guest is idle, switches to the synthetic conversation, and checks each displayed line through the signed app’s search field and inspector. It also checks a middle topic and three excluded controls. No database or Keychain access is needed. The signed app does not classify the web fixture as a messaging site.

## Resource measurements

The run file includes the helper hash where present. CPU time comes from kernel counters for the main process, reaped children and the current ranking helper. Samples retry if the helper starts or exits during a read. The separate reaped counter includes CPU used before the first sample by any worker that subsequently exited. Do not add it to the total. Earlier runs using ps could lose that worker's CPU time. Write bytes cover the parent only.

The report sums physical footprint and resident memory across the live processes and breaks out the helper's resident memory. The maximum is sampled between trials. Shared pages can be counted twice and a short peak can be missed. These numbers measure the guest during the trial, including pauses. Record quiet idle periods separately.

## Evidence boundaries

- `box` reads the real empty CLI prompt. `typed` uses guest keyboard events. `append` simulates the final paste of a dictation app. It does not test the microphone, Wispr's recognition, or an external model.
- The component harness loads the app source and UI with a fresh in-memory index. Both CLI clients use a loopback provider. A correct run needs the exact words, the animation and sidebar, no timetable, two image chips in the editor, two full-size source files, no leaked path and no submission. Seeing the first line appear is too early to declare success.
- `install` verifies and stages the packaged app separately. A passing harness by itself is not evidence that the packaged app has received input.
- Never publish private window contents, screenshots, logs or credentials as evidence.
