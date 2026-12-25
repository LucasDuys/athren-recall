//! Opt-in release probes. Run with cargo test --release --locked --lib stress:: -- --ignored --nocapture --test-threads=1
use super::*;
use std::collections::HashSet;
use std::fs;
use std::os::unix::fs::PermissionsExt;
use std::path::PathBuf;
use std::process;
use std::sync::mpsc;
use std::time::{Duration, Instant};
use store::DAY;

#[path = "retrieval.rs"]
mod retrieval;

const TOTAL: i64 = 1_000_000;
const KEY: &str = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef";

struct Scratch(PathBuf);
impl Scratch {
    fn dir(probe: &str, pid: u32) -> PathBuf {
        Path::new(env!("CARGO_MANIFEST_DIR"))
            .join("target")
            .join(format!("release-{probe}-{pid}"))
    }
    fn create(probe: &str) -> Result<Self> {
        let path = Self::dir(probe, process::id());
        fs::create_dir_all(path.parent().unwrap())?;
        fs::create_dir(&path)?;
        Ok(Self(path))
    }
}
impl Drop for Scratch {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).expect("remove only this test's index");
    }
}

fn report(label: &str, mut samples: Vec<Duration>) {
    samples.sort_unstable();
    let n = samples.len();
    let ms = |p: usize| samples[(p * n).div_ceil(100) - 1].as_secs_f64() * 1000.;
    println!(
        "{label}, n={n}, ms p50={:.2} p95={:.2} p99={:.2} max={:.2}",
        ms(50),
        ms(95),
        ms(99),
        ms(100)
    );
}

// 100 days of ten-hour working windows. Some actions share the exact same
// timestamp. Returning to posts and dashboards is normal, as is changing project.
fn sample(i: i64, now: i64) -> Event {
    let n = TOTAL - i - 1;
    let at = now - (n / 10_000) * DAY - ((n % 10_000) / 2 + 1) * 7200;
    let id = (i / 20) % 512;
    let project =
        ["Tandem", "Cedar", "Fernworks", "Marble", "Tern", "Indigo"][(i as usize / 137) % 6];
    let section = [
        "Reports",
        "Imports",
        "Shortcuts",
        "Settings",
        "Appearance",
        "Payments",
        "Activity",
        "Exports",
        "Search",
        "Contacts",
    ][(i as usize / 71) % 10];
    #[rustfmt::skip]
    let (source, kind, app, title, text, url) = match i {
        0 => ("screen", "post", "Chrome", "Mica skeuomorphic spring transition", "Willow interaction prototype", "https://x.com/willow/status/907105".into()),
        1 => ("browser", "page", "Chrome", "Antiquarian lighthouse", "Obsolete dispatch logic", "https://archive.test/antiquarian".into()),
        999_998 => ("browser", "page", "Chrome", "Zephyr rollover calendar", "Week boundary test", "https://demo.test/zephyr".into()),
        _ => match i % 20 {
            0 | 1 => ("browser", "page", "Chrome", "Ops dashboard", section, format!("https://ops.test/reports/{id}")),
            2 => ("screen", "post", "Chrome", "Card flip animation", "Depth, spring and release", format!("https://x.com/lake/status/{}", 10000 + id)),
            3 => ("browser", "mail", "Chrome", "Pricing review", section, format!("https://mail.google.com/mail/u/0/#inbox/ABcdef{id:05}")),
            4 => ("screen", "focus", "Xcode", "Project Navigator", section, String::new()),
            5 => ("codex", "prompt", "Codex", "Codex prompt", "Can you find the sidebar code and change its animation to match the tab switch?", String::new()),
            6 => ("screen", "click", "Finder", "Downloads", "Preview document", String::new()),
            7 | 8 => ("browser", "page", "Chrome", "Component library", "Popover and slide transitions", format!("https://design.test/components/{id}")),
            9 => ("screen", "page", "Chrome", "App sidebar", section, format!("https://app.test/features/{id}")),
            10 => ("screen", "focus", "Ghostty", "Workspace", section, String::new()),
            11 => ("claude", "prompt", "Claude Code", "Earlier conversation", "Trace the background worker and explain how rollback works.", String::new()),
            12 => ("screen", "click", "Chrome", section, "Open details", "https://app.test/".into()),
            13 | 14 => ("browser", "page", "Chrome", "SwiftUI reference", section, format!("https://docs.test/swiftui/{id}")),
            15 => ("screen", "focus", "Codex", "Engineering", section, String::new()),
            16 => ("screen", "page", "Chrome", "Operations dashboard", section, format!("https://ops.test/actions/{id}")),
            17 => ("screen", "click", "Xcode", "Project Navigator", "Search files", String::new()),
            18 => ("browser", "page", "Chrome", "Documentation", "Queue backpressure and retries", format!("https://docs.test/api/{id}")),
            _ => ("screen", "focus", "Xcode", "Build", section, String::new()),
        },
    };
    Event {
        at,
        source: source.into(),
        kind: kind.into(),
        app: app.into(),
        title: title.into(),
        text: format!("{text} · issue {}", i / 67),
        url,
        project: project.into(),
        ..Default::default()
    }
}

fn count(db: &Connection) -> Result<i64> {
    Ok(db.query_row("SELECT count(*) FROM events", [], |r| r.get(0))?)
}

fn probes(
    reader: Connection,
    shared: &Engine,
    requests: mpsc::Receiver<mpsc::Sender<()>>,
) -> Result<()> {
    let mut independent = Vec::new();
    let mut queued = Vec::new();
    for completed in requests {
        let start = Instant::now();
        let rows = store::list(
            &reader,
            "",
            "all",
            (0, 0),
            Utc::now().timestamp_millis(),
            48,
        )?;
        independent.push(start.elapsed());
        assert_eq!(rows.len(), 48);
        let start = Instant::now();
        let mut db = shared.db.lock().unwrap();
        let page = dispatch(&mut db, json!({"op":"list","filter":"all","limit":48}))?;
        queued.push(start.elapsed());
        assert_eq!(page.as_array().unwrap().len(), 48);
        completed.send(())?;
    }
    assert_eq!(queued.len(), 20);
    report("Read-only page during indexing", independent);
    report("Same engine page including wait for writer", queued);
    Ok(())
}

#[test]
#[ignore = "Retention pressure, attachments and read-only reopen"]
fn screen_retention_boundary() -> Result<()> {
    let temp = Scratch::create("retention")?;
    let path = temp.0.join("fixture");
    let now = Utc::now().timestamp_millis();
    let mut db = store::open(&path, KEY, false)?;
    let oldest = Event {
        at: now - 75_000 * 2_000,
        kind: "message".into(),
        app: "WhatsApp".into(),
        text: "Sequoia release".into(),
        source: "screen".into(),
        ..Default::default()
    };
    let id = store::insert(&db, &oldest, "oldest", None)?.unwrap();
    // Six uses leave a trace, never a lifetime extension or an implicit pin.
    for i in 1..=6 {
        let p = Event {
            at: now - i,
            source: "codex".into(),
            kind: "prompt".into(),
            ..Default::default()
        };
        let prompt = store::insert(&db, &p, &format!("prompt:{i}"), None)?.unwrap();
        db.execute(
            "INSERT INTO attached(prompt,source) VALUES(?1,?2)",
            [prompt, id],
        )?;
    }
    db.execute("UPDATE events SET uses=6 WHERE id=?", [id])?;
    db.execute(
        "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<74999)
         INSERT INTO events(at,kind,app,title,text,url,project,source,terms,identity)
         SELECT ?1+i*2000,'focus','Editor','Project','','','','screen','project','e:'||i FROM n",
        [oldest.at],
    )?;
    store::prune(&db, now, 30)?;
    let read = store::open(&path, KEY, true)?;
    let lookup =
        |db: &Connection| search::recall(db, "Find the Sequoia message", "", now, 0, false);
    let hits = lookup(&read)?;
    assert_eq!(hits[0].event.id, id);
    assert_eq!(hits[0].event.uses, 6);
    let last = Event {
        at: now,
        text: "New arrival".into(),
        ..oldest
    };
    store::insert(&db, &last, "current", None)?.unwrap();
    // One more than 75,000 within his days: it stays, unless the store is over its size.
    assert!(!store::trim(&mut db, now, 30, store::STORE_LIMIT)?);
    assert_eq!(lookup(&read)?[0].event.id, id);
    assert!(!store::trim(&mut db, now, 30, 0)?);
    // Whole from the oldest that is left.
    assert_eq!(store::kept_since(&db, now, 30)?, Some(now - 149_998_000));
    assert!(lookup(&read)?.is_empty());
    drop(read);
    drop(db);
    let read = store::open(&path, KEY, true)?;
    assert!(lookup(&read)?.is_empty());
    assert!(store::by_id(&read, id)?.is_none());
    assert_eq!(count(&read)?, 75006);
    let (age, links): (i64, i64) = read.query_row(
        "SELECT ?-min(at),(SELECT count(*) FROM attached) FROM events WHERE source='screen'",
        [now],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    assert_eq!((age, links), (149_998_000, 0));
    println!(
        "75,001 screen rows at 2 s each. All kept, and over its size evicted 41h40m six-use message, all six links cleared, six prompts retained. Oldest after reopen {age} ms."
    );
    Ok(())
}

#[test]
#[ignore = "Large screen backlog, time limit and pinned descendants"]
fn screen_backlog() -> Result<()> {
    let now = Utc::now().timestamp_millis();
    let mut db = store::open(Path::new(":memory:"), KEY, false)?;
    // Equal timestamps force the id tie-breaker at the boundary. Keep an
    // old favorite, a parent of a favorite, and 75,000 newest screen rows.
    db.execute(
        "WITH RECURSIVE n(i) AS (VALUES(1) UNION ALL SELECT i+1 FROM n WHERE i<75300)
         INSERT INTO events(at,kind,app,title,text,url,project,source,terms,identity,pinned)
         SELECT ?1,'focus','Editor','Project','','','','screen','project','e:'||i,i=1 FROM n",
        [now],
    )?;
    let child = Event {
        at: now,
        kind: "note".into(),
        source: "memory".into(),
        ..Default::default()
    };
    let pin = store::insert(&db, &child, "child", Some(2))?.unwrap();
    db.execute("UPDATE events SET pinned=1 WHERE id=?", [pin])?;
    let old = Event {
        at: now - 40 * DAY,
        source: "browser".into(),
        ..child
    };
    let expired = store::insert(&db, &old, "expired", None)?.unwrap();
    assert!(!store::trim(&mut db, now, 30, store::STORE_LIMIT)?);
    assert!(store::by_id(&db, expired)?.is_none());
    assert_eq!(count(&db)?, 75301);
    // From here on as if it were over its size.
    assert!(store::trim(&mut db, now, 30, 0)?);
    assert_eq!(count(&db)?, 75301 - 64);
    assert!(store::by_id(&db, 3)?.is_none());
    assert!(store::by_id(&db, 67)?.is_some());
    for _ in 0..3 {
        assert!(store::trim(&mut db, now, 30, 0)?);
    }
    assert!(!store::trim(&mut db, now, 30, 0)?);
    assert_eq!(count(&db)?, 75003);
    for id in [1, 2, pin, 301, 75300] {
        assert!(store::by_id(&db, id)?.is_some());
    }
    assert!(store::by_id(&db, 300)?.is_none());
    store::prune(&db, now, 30)?;
    assert_eq!(count(&db)?, 75003);
    println!(
        "Screen backlog 75,300 → 75,000 newest + favorite + parent. Kept pinned child. Expired and oldest removed first."
    );
    Ok(())
}

#[test]
#[ignore = "One million synthetic validated events, temporary SQLCipher index"]
fn million() -> Result<()> {
    let temp = Scratch::create("million")?;
    let path = temp.0.join("index");
    let now = Utc::now().timestamp_millis();
    let mut db = store::open(&path, KEY, false)?;
    let prefs = store::configure(
        &mut db,
        Preferences {
            days: 180,
            browser: true,
            mail: true,
            snippets: true,
            mcp: true,
            scope: "/test/Tandem".into(),
            excluded_apps: vec!["Excluded".into()],
            excluded_domains: vec!["hidden.test".into()],
            ..Default::default()
        },
        now,
    )?;
    let reader = store::open(&path, KEY, true)?;
    let writer = Engine {
        db: Mutex::new(db),
        counters: None,
    };
    let start = Instant::now();
    let (send, receive) = mpsc::channel();
    let mut durations = Vec::new();
    let mut pin = 0;
    let mut stale = 0;
    let mut forget = 0;
    let mut project_prompt = 0;
    std::thread::scope(|scope| -> Result<()> {
        let shared = &writer;
        let worker = scope.spawn(move || probes(reader, shared, receive).unwrap());
        for batch in 0..TOTAL / 1000 {
            let at = Instant::now();
            let mut db = writer.db.lock().unwrap();
            let tx = db.transaction()?;
            let mut probe = None;
            for i in batch * 1000..(batch + 1) * 1000 {
                let key = format!("fixture:{i}");
                let e = sample(i, now);
                let id = store::record(&tx, &prefs, e.clone(), &key)?.expect("permitted fixture");
                match i {
                    0 => {
                        pin = id;
                        tx.execute("UPDATE events SET pinned=1 WHERE id=?", [id])?;
                    }
                    1 => stale = id,
                    999_998 => forget = id,
                    _ if e.kind == "prompt" && e.project == "Tandem" => project_prompt = id,
                    _ => {}
                }
                if i % 100 == 0 {
                    assert!(store::record(&tx, &prefs, e.clone(), &key)?.is_none());
                }
                if i % 1000 == 0 {
                    let mut denied = e;
                    match batch % 3 {
                        0 => denied.app = "Excluded".into(),
                        1 => denied.url = "https://sub.hidden.test/docs".into(),
                        _ => denied.at = 0,
                    }
                    assert!(
                        store::record(&tx, &prefs, denied, &format!("forbidden:{i}"))?.is_none()
                    );
                }
                if i % 50000 == 25_001 {
                    let (complete, wait) = mpsc::channel();
                    send.send(complete)?;
                    probe = Some(wait);
                }
            }
            tx.commit()?;
            durations.push(at.elapsed());
            drop(db);
            // Give an already queued read the next turn, matching FIFO requests.
            if let Some(wait) = probe {
                wait.recv()?;
            }
            if batch % 100 == 99 {
                println!(
                    "Validated {} entries in {:.2}s",
                    (batch + 1) * 1000,
                    start.elapsed().as_secs_f64()
                );
            }
        }
        drop(send);
        worker.join().unwrap();
        Ok(())
    })?;
    report("Index transactions of 1000", durations);
    drop(writer);
    println!(
        "Stored {TOTAL} distinct events, suppressed 10000 duplicates and 1000 denied attempts, {:.1} MiB",
        fs::metadata(&path)?.len() as f64 / 1048576.
    );
    let start = Instant::now();
    let mut db = store::open(&path, KEY, false)?;
    let opened = start.elapsed();
    let hits = dispatch(
        &mut db,
        json!({"op":"recall","query":"Find that Mica skeuomorphic tweet from willow"}),
    )?;
    assert_eq!(hits[0]["event"]["id"], pin);
    assert_eq!(hits[0]["selected"], true);
    println!(
        "New connection (OS cache unchanged) {opened:?}, including first recall {:?}",
        start.elapsed()
    );
    assert_eq!(count(&db)?, TOTAL);
    assert_eq!(dispatch(&mut db, json!({"op":"summary"}))?["total"], TOTAL);
    if std::env::var("RECALL_TEST_AGED_REPLAY").as_deref() == Ok("1") {
        // Make an isolated copy of the closed writer's checkpoint. The Swift
        // replay can change retention and import patterns without mutating the
        // timing or pruning fixture used below.
        let busy: i64 = db.query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |r| r.get(0))?;
        assert_eq!(busy, 0, "could not checkpoint the replay fixture");
        let replay = temp.0.join("replay");
        fs::copy(&path, &replay)?;
        // Ten of its hundred days are past their time there, for the app's clean-up beside new visits. Written as it stands
        // in the store: choosing fewer days would remove them at once.
        let shorter = Preferences {
            days: 90,
            ..prefs.clone()
        };
        let copy = store::open(&replay, KEY, false)?;
        store::set(&copy, "preferences", &serde_json::to_string(&shorter)?)?;
        drop(copy);
        let result = process::Command::new(
            Path::new(env!("CARGO_MANIFEST_DIR")).join(".work/trace-million"),
        )
        .arg("--aged")
        .arg(&replay)
        .status()?;
        assert!(result.success(), "Aged replay failed");
    }
    let mut times = Vec::new();
    for prompt in [
        "Mica skeuomorphic",
        "Find my latest Codex prompt",
        "Use that animation on the sidebar",
        "Tandem Ops dashboard",
        "Find the Zephyr rollover calendar page",
        "Find a CSV parser for pandas",
        "How did I phrase the sidebar prompt in Codex last week?",
        "How do I fix these odd animation transitions and sidebar actions in the latest Codex prompt from Tandem UI for payments?",
    ] {
        let mut samples = Vec::new();
        for _ in 0..8 {
            let start = Instant::now();
            let result = dispatch(
                &mut db,
                json!({"op":"recall","query":prompt,"project":"Tandem"}),
            )?;
            samples.push(start.elapsed());
            if prompt.contains("pandas") {
                assert_eq!(result, json!([]));
            } else {
                assert!(result[0]["event"]["id"].as_i64().is_some(), "{prompt}");
            }
            if prompt.contains("Zephyr") {
                assert_eq!(result[0]["event"]["id"], forget);
            }
            if prompt.contains("Mica") {
                assert_eq!(result[0]["event"]["id"], pin);
            }
        }
        times.extend_from_slice(&samples);
        report(prompt, samples);
    }
    report("Context retrieval at 1M", times);
    let mut cursor = (0, 0);
    let mut ids = HashSet::new();
    let mut pages = Vec::new();
    for _ in 0..20 {
        let start = Instant::now();
        let rows = store::list(&db, "", "all", cursor, now, 48)?;
        pages.push(start.elapsed());
        assert_eq!(rows.len(), 48);
        for e in rows {
            assert!(ids.insert(e.id));
            assert!(cursor == (0, 0) || (e.at, e.id) < cursor);
            cursor = (e.at, e.id);
        }
    }
    report("Cursor paging with equal timestamps", pages);
    let prior = now - 52 * DAY;
    let rows = store::list_since(
        &db,
        "",
        ("all", "", false),
        (prior - DAY, 0),
        (prior, 0),
        now,
        48,
    )?;
    assert_eq!(rows.len(), 48);
    assert!(rows.iter().all(|e| (prior - DAY..prior).contains(&e.at)));
    for (filter, q) in [
        ("all", "Tandem"),
        ("all", "Zephyr"),
        ("library", ""),
        ("library", "animation"),
        ("saved", ""),
    ] {
        let start = Instant::now();
        let rows = store::list(&db, q, filter, (0, 0), now, 48)?;
        println!(
            "UI {filter} {q:?} in {:?}, {} rows",
            start.elapsed(),
            rows.len()
        );
        match (filter, q) {
            ("saved", _) => assert_eq!(rows[0].id, pin),
            (_, "Zephyr") => assert_eq!(rows[0].id, forget),
            ("library", _) => assert_eq!(
                rows.iter().map(|e| &e.url).collect::<HashSet<_>>().len(),
                48
            ),
            _ => assert_eq!(rows.len(), 48),
        }
    }
    let start = Instant::now();
    assert_eq!(dispatch(&mut db, json!({"op":"share","id":forget}))?, true);
    let fetch = json!({"op":"agentFetch","project":prefs.scope,"id":forget});
    dispatch(&mut db, fetch.clone())?;
    // Browser activity follows the connected agent. A shared coding prompt
    // stays in its own project, including after a large import and reopen.
    dispatch(
        &mut db,
        json!({"op":"agentFetch","project":"/test/Other","id":forget}),
    )?;
    assert!(project_prompt > 0);
    dispatch(&mut db, json!({"op":"share","id":project_prompt}))?;
    dispatch(
        &mut db,
        json!({"op":"agentFetch","project":prefs.scope,"id":project_prompt}),
    )?;
    assert!(
        dispatch(
            &mut db,
            json!({"op":"agentFetch","project":"/test/Other","id":project_prompt})
        )
        .is_err()
    );
    dispatch(&mut db, json!({"op":"forget","id":forget}))?;
    assert!(dispatch(&mut db, fetch).is_err());
    assert!(store::record(&db, &prefs, sample(999_998, now), "fixture:999998")?.is_none());
    assert!(store::list(&db, "Zephyr", "all", (0, 0), now, 1)?.is_empty());
    println!(
        "Share, scope check, forget, no reimport and FTS removal {:?}",
        start.elapsed()
    );
    let start = Instant::now();
    store::prune(&db, now, 30)?;
    let elapsed = start.elapsed();
    assert!(store::by_id(&db, stale)?.is_none());
    assert!(store::by_id(&db, pin)?.unwrap().pinned);
    assert!(store::list(&db, "Antiquarian", "all", (0, 0), now, 1)?.is_empty());
    let retained = count(&db)?;
    // 30 days keep all 150,000 imports less the forgotten page, all
    // 150,000 screen items and the old pin.
    assert_eq!(retained, 300_000);
    drop(db);
    let db = store::open(&path, KEY, true)?;
    assert_eq!(count(&db)?, retained);
    let free: i64 = db.query_row("PRAGMA freelist_count", [], |r| r.get(0))?;
    let pages: i64 = db.query_row("PRAGMA page_count", [], |r| r.get(0))?;
    println!(
        "Pruned to {retained} in {elapsed:?}, old pin retained, old unpinned removed, reopened file {:.1} MiB ({:.1}% of pages reusable)",
        fs::metadata(&path)?.len() as f64 / 1048576.,
        100. * free as f64 / pages as f64
    );
    Ok(())
}

#[test]
#[ignore = "Crash one disposable writer process and verify SQLCipher recovery"]
fn recovery() -> Result<()> {
    const CHILD: &str = "RECALL_TEST_WRITER_PARENT";
    let now = Utc::now().timestamp_millis();
    if let Ok(pid) = std::env::var(CHILD) {
        let path = Scratch::dir("recovery", pid.parse()?).join("crash");
        let mut db = store::open(&path, KEY, false)?;
        let tx = db.transaction()?;
        for i in 1..8192 {
            store::insert(&tx, &sample(i, now), &format!("row:{i}"), None)?;
        }
        // Deliberately skip transaction rollback and all destructor cleanup.
        process::exit(76);
    }
    let temp = Scratch::create("recovery")?;
    let path = temp.0.join("crash");
    let db = store::open(&path, KEY, false)?;
    let id = store::insert(&db, &sample(0, now), "row:0", None)?.unwrap();
    drop(db);
    let status = process::Command::new(std::env::current_exe()?)
        .args(["--ignored", "--exact", "stress::recovery"])
        .env(CHILD, process::id().to_string())
        .status()?;
    assert_eq!(status.code(), Some(76));
    assert!(fs::metadata(temp.0.join("crash-wal"))?.len() > 0);
    let mut db = store::open(&path, KEY, false)?;
    assert_eq!(count(&db)?, 1);
    assert_eq!(store::by_id(&db, id)?.unwrap().title, sample(0, now).title);
    let tx = db.transaction()?;
    for i in 0..8192 {
        let row = store::insert(&tx, &sample(i, now), &format!("row:{i}"), None)?;
        assert_eq!(row.is_some(), i != 0);
    }
    tx.commit()?;
    assert_eq!(count(&db)?, 8192);
    drop(db);
    let bytes = fs::read(&path)?;
    assert!(!bytes.windows(12).any(|w| w == b"skeuomorphic"));
    let damaged = temp.0.join("damaged");
    let mut invalid = bytes.clone();
    invalid[24] ^= 1;
    fs::write(&damaged, &invalid)?;
    let mode = fs::metadata(&path)?.permissions();
    fs::set_permissions(&path, fs::Permissions::from_mode(0o000))?;
    let denied = store::open(&path, KEY, true).is_err();
    fs::set_permissions(&path, mode)?;
    assert!(denied);
    for reader in [false, true] {
        assert!(store::open(&damaged, KEY, reader).is_err());
        assert!(store::open(&path, "", reader).is_err());
        assert!(store::open(&path, &"f".repeat(64), reader).is_err());
        assert!(store::open(&path.join("not-a-directory"), KEY, reader).is_err());
    }
    assert!(fs::read(damaged)? == invalid);
    assert!(fs::read(&path)? == bytes);
    let db = store::open(&path, KEY, true)?;
    assert_eq!(count(&db)?, 8192);
    assert!(db.execute("DELETE FROM events", []).is_err());
    println!(
        "Interrupted 8191-record transaction rolled back, resumed to 8192 unique records. Revoked file access, unavailable path, empty or incorrect keys, damaged ciphertext and read-only writes failed safely."
    );
    Ok(())
}

#[test]
fn dense_recall_uses_event_time_and_preserves_rare_words_pins_and_scope() -> Result<()> {
    let now = Utc::now().timestamp_millis();
    let mut db = store::open(Path::new(":memory:"), KEY, false)?;
    let scope = "/test/Cedar";
    store::configure(
        &mut db,
        Preferences {
            scope: scope.into(),
            hooks: true,
            ..Default::default()
        },
        now,
    )?;
    let tx = db.transaction()?;
    let post = |n, age, title: &str| {
        let item = Event {
            at: now - age,
            kind: "post".into(),
            source: "screen".into(),
            title: title.into(),
            url: format!("https://x.com/sky/status/{n}"),
            app: "Chrome".into(),
            ..Default::default()
        };
        store::insert(&tx, &item, &format!("post:{n}"), None).map(Option::unwrap)
    };
    // Insert the newest first, then bury it behind several thousand old arrivals.
    let latest = post(0, 2000, "Catalyst")?;
    let codex = store::insert(&tx, &sample(999_985, now), "latest-prompt", None)?.unwrap();
    let saved = post(1, 70 * DAY, "Pulsar")?;
    tx.execute("UPDATE events SET shared=1,pinned=1 WHERE id=?", [saved])?;
    let both = post(2, 12 * DAY, "Catalyst Pulsar")?;
    let rare = post(3, 8 * DAY, "Archipelago Catalyst")?;
    post(4, DAY, "Marigold")?;
    post(5, DAY, "Marigold")?;
    for n in 6..4500 {
        post(
            n,
            2 * DAY + n,
            if n % 2 == 0 { "Catalyst" } else { "Pulsar" },
        )?;
    }
    tx.commit()?;
    let selected = |query: &str, project: &str| -> Result<Vec<i64>> {
        Ok(
            search::recall(&db, query, project, now, 0, !project.is_empty())?
                .iter()
                .filter(|h| h.selected)
                .map(|h| h.event.id)
                .collect(),
        )
    };
    assert_eq!(selected("my latest catalyst tweet", "")?, vec![latest]);
    assert_eq!(selected("Find my last Codex prompt", "")?, vec![codex]);
    assert_eq!(selected("Find my latest Codex prompt", "")?, vec![codex]);
    assert_eq!(selected("that pulsar tweet", "")?, vec![saved]);
    assert_eq!(selected("that pulsar tweet", scope)?, vec![saved]);
    assert!(selected("that pulsar tweet", "/test/Other")?.is_empty());
    assert_eq!(selected("find the catalyst pulsar tweet", "")?, vec![both]);
    assert_eq!(
        selected("find the catalyst tweet from 12 days ago", "")?,
        vec![both]
    );
    assert_eq!(
        selected("find that catalyst archipelago tweet", "")?,
        vec![rare]
    );
    let hits = search::recall(&db, "that marigold tweet", "", now, 0, false)?;
    assert_eq!(hits[0].reason, "Two close matches");
    assert!(hits.iter().all(|h| !h.selected));
    Ok(())
}

#[test]
#[ignore = "Check bulk expiry rollback, secure deletion and nested settings transaction"]
fn prune_rollback() -> Result<()> {
    let now = Utc::now().timestamp_millis();
    let mut db = store::open(Path::new(":memory:"), KEY, false)?;
    let tx = db.transaction()?;
    let mut item = Event {
        at: now - 80 * DAY,
        kind: "page".into(),
        app: "Chrome".into(),
        source: "browser".into(),
        title: "Wintergreen".into(),
        ..Default::default()
    };
    for n in 0..16_010 {
        store::insert(&tx, &item, &format!("row:{n}"), None)?;
    }
    item.title = "Cinnamon".into();
    let parent = store::insert(&tx, &item, "parent", None)?.unwrap();
    let pinned = store::insert(&tx, &item, "pin", Some(parent))?.unwrap();
    tx.execute("UPDATE events SET pinned=1 WHERE id=?", [pinned])?;
    tx.execute_batch("INSERT INTO aliases VALUES ('mirror',1); INSERT INTO details VALUES (1,'{}');
        CREATE TRIGGER interrupt_expiry BEFORE DELETE ON events WHEN OLD.id=11 BEGIN SELECT RAISE(FAIL,'interrupted expiry'); END;")?;
    tx.commit()?;
    assert!(store::prune(&db, now, 30).is_err());
    assert_eq!(count(&db)?, 16_012);
    assert_eq!(
        db.query_row(
            "SELECT count(*) FROM sqlite_master WHERE name='del' AND type='trigger'",
            [],
            |r| r.get::<_, i64>(0)
        )?,
        1
    );
    db.execute_batch(
        "DROP TRIGGER interrupt_expiry; INSERT INTO words(words,rank) VALUES('integrity-check',1);",
    )?;
    // It has cleaned up before: the clock is right (clean_time).
    store::set(&db, "clean_time", &format!("{now},{now},{},-1", i64::MAX))?;
    let shorter = Preferences {
        days: 14,
        ..Default::default()
    };
    store::configure(&mut db, shorter, now)?;
    assert_eq!(count(&db)?, 2);
    assert!(store::by_id(&db, parent)?.is_some() && store::by_id(&db, pinned)?.unwrap().pinned);
    assert!(store::list(&db, "Wintergreen", "all", (0, 0), now, 1)?.is_empty());
    assert_eq!(
        db.query_row(
            "SELECT (SELECT count(*) FROM aliases)+(SELECT count(*) FROM details)",
            [],
            |r| r.get::<_, i64>(0)
        )?,
        0
    );
    assert_eq!(
        db.query_row(
            "SELECT v FROM words_config WHERE k='secure-delete'",
            [],
            |r| r.get::<_, i64>(0)
        )?,
        1
    );
    assert_eq!(
        db.query_row("PRAGMA secure_delete", [], |r| r.get::<_, i64>(0))?,
        1
    );
    dispatch(&mut db, json!({"op":"forget","id":parent}))?;
    assert_eq!(count(&db)?, 0);
    db.execute_batch("INSERT INTO words(words,rank) VALUES('integrity-check',1);")?;
    Ok(())
}

// What a store costs up to STORE_LIMIT and a little beyond, beside one of 75,000 items: a busy day has 3,250 of them,
// more than half pages with their words. It fails when at the limit what a draft looks up takes more than twice
// as long as at 75,000 or more than 250 ms, or a new visit waits more than 60 ms for a step of cleaning up, and names the size
// that does hold. A few minutes and 1 GB of free disk; run it alone (HEAVY=normal), it measures time.
#[test]
#[ignore = "Fills a temporary encrypted store up to its size limit"]
fn full_store() -> Result<()> {
    const DAILY: i64 = 3_250;
    let temp = Scratch::create("full")?;
    let path = temp.0.join("index");
    let now = Utc::now().timestamp_millis();
    let mut db = store::open(&path, KEY, false)?;
    let p = Preferences {
        days: 365,
        ..Default::default()
    };
    store::configure(&mut db, p.clone(), now)?;
    // Made-up words, a few of them everywhere and most of them rare, as in real text: 400 is in one page of twenty, 5000 in
    // one of a hundred. The z ends a word: a lookup takes everything that begins with what he typed.
    let word = |mut n: usize| {
        let mut out = String::new();
        while n > 0 {
            out.push_str(["ka", "ro", "lim", "te", "sun", "vo", "ber", "ni"][n % 8]);
            n /= 8;
        }
        out + "z"
    };
    let mut seed = 7u64;
    let mut prose = move |chars: usize| {
        let mut out = String::new();
        while out.len() < chars {
            seed = seed.wrapping_mul(6_364_136_223_846_793_005).wrapping_add(1);
            let random = (seed >> 33) as f64 / (1u64 << 31) as f64;
            out += &word((40_000. * random.powi(4)) as usize + 3);
            out.push(' ');
        }
        out
    };
    let row = |i: i64, at: i64, text: String| {
        let (kind, app, url) = match i % 20 {
            0..11 => (
                "page",
                "Google Chrome",
                format!("https://site{}.example/read/{i}", i % 700),
            ),
            11 => ("message", "WhatsApp", String::new()),
            12..16 => ("click", "Google Chrome", String::new()),
            _ => ("focus", "Ghostty", String::new()),
        };
        Event {
            at,
            kind: kind.into(),
            app: app.into(),
            title: text.chars().take(60).collect(),
            text: if i % 20 < 12 { text } else { String::new() },
            url,
            source: "screen".into(),
            ..Default::default()
        }
    };
    let mut rows = 0;
    let started = Instant::now();
    let slow = |times: &[Duration]| {
        let mut ms: Vec<f64> = times.iter().map(|t| t.as_secs_f64() * 1000.).collect();
        ms.sort_by(f64::total_cmp);
        ms[(ms.len() * 95).div_ceil(100) - 1]
    };
    let (mut first, mut last, mut holds, mut failed) = (0f64, 0, 0, false);
    for part in [0, 70, 85, 100, 120] {
        let bytes = store::STORE_LIMIT / 100 * part;
        // Newest last, as they come in.
        while (rows < 75_000 || store::used(&db)? < bytes) && started.elapsed().as_secs() < 360 {
            let tx = db.transaction()?;
            for _ in 0..1000 {
                let at = now - 364 * DAY + rows * (DAY / DAILY);
                let body = prose(if rows % 20 < 11 { 2400 } else { 300 });
                store::insert(&tx, &row(rows, at, body), &format!("full:{rows}"), None)?;
                rows += 1;
            }
            tx.commit()?;
        }
        assert!(
            store::used(&db)? >= bytes,
            "not shown: {} MB in six minutes is all this Mac wrote",
            store::used(&db)? / 1_000_000
        );
        let end = now - 364 * DAY + rows * (DAY / DAILY);
        println!(
            "{rows} items, {} days at {DAILY} a day, {} MB, {:.0} s",
            rows / DAILY,
            store::used(&db)? / 1_000_000,
            started.elapsed().as_secs_f64()
        );
        let reader = store::open(&path, KEY, true)?;
        // Rare words as they stand, and the beginnings of common ones, which nearly every page has. The slower kind counts.
        let mut lookup = 0f64;
        for common in [false, true] {
            let mut times = Vec::new();
            for n in 0..60 {
                let starts = ["karo", "limte", "sunvo", "berni", "rolim"];
                let draft = if common {
                    format!("use the {} {} page", starts[n % 5], starts[(n + 2) % 5])
                } else {
                    format!("use the {} {} page", word(400 + n), word(5000 + n))
                };
                let start = Instant::now();
                search::seen_window(&reader, &draft, end, end, 0, &Default::default())?;
                search::recall(&reader, &draft, "", end, 0, false)?;
                times.push(start.elapsed());
            }
            lookup = lookup.max(slow(&times));
            let kind = if common {
                "beginnings of common words"
            } else {
                "rare words"
            };
            report(&format!("What a draft looks up, {kind}"), times);
        }
        let mut times = Vec::new();
        for _ in 0..60 {
            let start = Instant::now();
            store::list(&reader, "", "all", (0, 0), end, 48)?;
            times.push(start.elapsed());
        }
        report("First page of Activity", times);
        let mut times = Vec::new();
        for n in 0..60 {
            let e = row(0, end + n, prose(2400));
            let start = Instant::now();
            store::record(&db, &p, e, &format!("new:{rows}:{n}"))?.unwrap();
            times.push(start.elapsed());
        }
        report("A new page", times);
        let mut times = Vec::new();
        for _ in 0..30 {
            let start = Instant::now();
            store::expire(&db, end, 365)?;
            assert!(!store::trim(&mut db, end, 365, i64::MAX)?);
            times.push(start.elapsed());
        }
        report("Clean-up with nothing to do", times);
        if part == 0 {
            first = lookup;
            (last, holds) = (store::used(&db)?, store::used(&db)?);
            continue;
        }
        // A new page that comes in just as a step begins.
        let mut times = Vec::new();
        let before = count(&db)?;
        for n in 0..40 {
            let e = row(0, end + 100 + n, prose(2400));
            let start = Instant::now();
            assert!(store::trim(&mut db, end, 365, 0)?);
            store::record(&db, &p, e, &format!("wait:{rows}:{n}"))?.unwrap();
            times.push(start.elapsed());
        }
        let wait = slow(&times);
        report("A new page that waits for a step", times);
        let size = store::used(&db)?;
        let good = lookup <= (2. * first).min(250.) && wait <= 60.;
        if good && holds == last {
            holds = size;
        }
        last = size;
        // Beyond the limit it only shows whether there is room for more.
        failed |= !good && part <= 100;
        println!(
            "{} MB: {} items gone in 40 steps, a lookup {lookup:.0} ms, {:.2} times that at 75,000, a waiting page {wait:.0} ms: {}",
            size / 1_000_000,
            before + 40 - count(&db)?,
            lookup / first,
            if good { "holds" } else { "TOO MUCH" }
        );
    }
    println!("The largest size that holds: {} MB", holds / 1_000_000);
    assert!(
        !failed,
        "STORE_LIMIT of {} MB is too much",
        store::STORE_LIMIT / 1_000_000
    );
    Ok(())
}
