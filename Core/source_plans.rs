//! Release-only coverage and query plan probes for source-specific lookup.
use super::*;
use chrono::{Local, TimeZone};
use rusqlite::params;

fn variations(db: &Connection, kind: &str, query: &str, target: i64) -> Result<[bool; 7]> {
    let lookup = |q: &str| search::recall(db, q, "/fixtures/Demo", NOW, 0, false);
    let typo = lookup(&query.replace("Sequoia", "Seqouia"))?;
    let suggested = typo.iter().any(|h| h.event.id == target && !h.selected);
    let mut other = row(1, kind, "button sequoia alternative");
    other.project = "Other".into();
    let peer = put(db, 100_000, other)?;
    let scoped = lookup(query)?;
    let excluded =
        scoped.iter().any(|h| h.event.id == target) && scoped.iter().all(|h| h.event.id != peer);
    db.execute("UPDATE events SET project='' WHERE id=?", [peer])?;
    let both = lookup(query)?;
    let ambiguous = [target, peer]
        .iter()
        .all(|id| both.iter().any(|h| h.event.id == *id && !h.selected));
    let mut calendar = [false; 2];
    // Both sides of the local calendar boundary, including the 23h
    // spring day and 25h autumn day in Europe/Amsterdam.
    for (i, (month, day)) in [(3, 29), (10, 25)].into_iter().enumerate() {
        let midnight = |d| {
            Local
                .with_ymd_and_hms(2026, month, d, 0, 0, 0)
                .earliest()
                .unwrap()
                .timestamp_millis()
        };
        let (start, end) = (midnight(day), midnight(day + 1));
        db.execute("UPDATE events SET at=? WHERE id=?", params![start, target])?;
        db.execute("UPDATE events SET at=? WHERE id=?", params![end, peer])?;
        let hits = search::recall(db, &format!("{query} yesterday"), "", end + 1000, 0, false)?;
        calendar[i] =
            hits.iter().any(|h| h.event.id == target) && hits.iter().all(|h| h.event.id != peer);
    }
    db.execute("DELETE FROM events WHERE id=?", [peer])?;
    let mut title_only = row(1, kind, "");
    title_only.title = "Sequoia button".into();
    db.execute(
        "UPDATE events SET at=?,text='',title=?,terms=? WHERE id=?",
        params![
            title_only.at,
            title_only.title,
            search::index(&title_only),
            target
        ],
    )?;
    let title = lookup(query)?;
    let no_quote = title
        .iter()
        .all(|h| h.event.id != target || h.quote.is_empty() && !h.selected);
    store::forget(db, target)?;
    let absent = lookup(query)?.is_empty();
    Ok([
        absent,
        ambiguous,
        suggested,
        no_quote,
        excluded,
        calendar[0],
        calendar[1],
    ])
}

#[test]
#[ignore = "192 independent SQLCipher fixtures, run in release mode"]
fn requested_sources_survive_global_candidate_pressure() -> Result<()> {
    let hours = [(3, 29), (10, 25)].map(|(m, d)| {
        let midnight = |day| {
            Local
                .with_ymd_and_hms(2026, m, day, 0, 0, 0)
                .earliest()
                .unwrap()
        };
        (midnight(d + 1) - midnight(d)).num_hours()
    });
    println!("Local calendar day lengths: {hours:?} hours");
    let mut coverage = Vec::new();
    let mut variants = Vec::new();
    for (kind, modifier, query) in [
        ("message", "", "Find the Sequoia message"),
        (
            "message",
            "button ",
            "Use the button from the Sequoia message",
        ),
        ("mail", "", "Find the Sequoia email"),
        ("prompt", "", "Find the Sequoia prompt"),
    ] {
        let mut count = 0;
        let mut totals = [0; 7];
        let mut samples = Vec::new();
        for background in [0, 2000] {
            for newer in [49, 50, 150] {
                for overlap in [0, 78, 127, 128, 500, 1740, 2100, 5000] {
                    let mut db = store::open(Path::new(":memory:"), KEY, false)?;
                    let tx = db.transaction()?;
                    let target = put(&tx, 1, row(1, kind, &long(&format!("{modifier}sequoia"))))?;
                    for i in 2..newer + 2 {
                        put(&tx, i, row(i, kind, &format!("tickets {i}")))?;
                    }
                    for i in newer + 2..newer + overlap + 2 {
                        put(
                            &tx,
                            i,
                            row(i, "page", &format!("{kind} {modifier}sequoia {i}")),
                        )?;
                    }
                    for i in newer + overlap + 2..newer + overlap + background + 2 {
                        let mut page = row(i, "page", &format!("unrelated {i}"));
                        page.title = "Changelog".into();
                        put(&tx, i, page)?;
                    }
                    tx.commit()?;
                    let start = Instant::now();
                    let hits = search::recall(&db, query, "", NOW, 0, false)?;
                    samples.push(start.elapsed());
                    count += usize::from(hits.iter().any(|h| h.event.id == target));
                    for (n, pass) in totals.iter_mut().zip(variations(&db, kind, query, target)?) {
                        *n += usize::from(pass);
                    }
                }
            }
        }
        report(
            &format!("requested {modifier}{kind}, exact ID {count}/48"),
            samples,
        );
        coverage.push(count);
        println!("absent, ambiguous, typo review, title only, project, spring, autumn: {totals:?}");
        variants.push(totals);
    }
    assert_eq!(coverage, [48; 4]);
    assert_eq!(variants, [[48; 7]; 4]);
    Ok(())
}

// Keep the pre-optimization statement for a repeatable comparison on the
// actual SQLCipher build. Time the compiled resolver separately.
fn legacy_message_sql(join: &str) -> String {
    format!("SELECT {} FROM words {join} events e ON e.id=words.rowid
        WHERE words MATCH ?1 AND e.kind='message' AND e.source='screen' AND e.text!=''
        AND e.rejected=0 AND e.at>=?2 AND e.at<?3
        AND (?4='' OR instr(lower(e.app),?4) OR instr(e.url,?4) OR (?4='imessage' AND e.app='Messages'))
        ORDER BY e.at DESC,e.id DESC LIMIT 50",store::COLUMNS)
}

fn compare_plans(db: &Connection) -> Result<()> {
    for (sql, (label, pattern)) in search::message_statements().into_iter().zip([
        ("latest", ""),
        ("recent", r#"["tickets"]"#),
        ("text", "\"sequoia\"*"),
    ]) {
        let plan = db
            .prepare(&format!("EXPLAIN QUERY PLAN {sql}"))?
            .query_map(params![pattern, 0, NOW, "", "", ""], |r| {
                r.get::<_, String>(3)
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        println!("current {label}: {}", plan.join(", "));
    }
    for join in ["JOIN", "CROSS JOIN"] {
        let sql = legacy_message_sql(join);
        let explain = format!("EXPLAIN QUERY PLAN {sql}");
        let plan = db
            .prepare(&explain)?
            .query_map(params!["\"message\" AND \"sequoia\"*", 0, NOW, ""], |r| {
                r.get::<_, String>(3)
            })?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        println!("{join}: {}", plan.join(", "));
        let mut stmt = db.prepare(&sql)?;
        for (term, expected) in [("sequoia", 1), ("tickets", 50)] {
            let pattern = format!("\"message\" AND \"{term}\"*");
            let mut samples = Vec::new();
            for i in 0..6 {
                let interrupt = db.get_interrupt_handle();
                let (done, wait) = mpsc::channel::<()>();
                let timer = std::thread::spawn(move || {
                    if let Err(mpsc::RecvTimeoutError::Timeout) =
                        wait.recv_timeout(Duration::from_millis(380))
                    {
                        interrupt.interrupt();
                    }
                });
                let started = Instant::now();
                let rows = stmt
                    .query_map(params![pattern, 0, NOW, ""], store::event)?
                    .collect::<rusqlite::Result<Vec<_>>>();
                let time = started.elapsed();
                let _ = done.send(());
                timer.join().unwrap();
                if rows.as_ref().is_err_and(|e| {
                    e.sqlite_error_code() == Some(rusqlite::ErrorCode::OperationInterrupted)
                }) {
                    println!(
                        "{join} {term}: interrupted at {:.1} ms",
                        time.as_secs_f64() * 1000.
                    );
                    break;
                }
                let rows = rows?;
                assert_eq!(rows.len(), expected);
                if expected == 1 {
                    assert_eq!(rows[0].id, 1)
                }
                if i > 0 {
                    samples.push(time);
                    if time > Duration::from_millis(75) {
                        break;
                    }
                }
            }
            if !samples.is_empty() {
                report(&format!("{join} {term}"), samples);
            }
        }
    }
    Ok(())
}

fn timed_lookups(db: &Connection, target: i64) -> Result<()> {
    for (label, q, expected) in [
        ("rare", "Find the Sequoia message", 1),
        ("common", "Find the tickets message", 3),
        ("broad", "Find the latest WhatsApp message", 3),
        ("absent", "Find the marigold message", 0),
        ("service", "Find the WhatsApp message about Sequoia", 1),
        ("date", "Find the Sequoia message from two days ago", 1),
    ] {
        let mut samples = Vec::new();
        for i in 0..12 {
            let start = Instant::now();
            let hits = search::recall(db, q, "", NOW, 0, false)?;
            let elapsed = start.elapsed();
            if i == 0 && label == "rare" {
                println!(
                    "first rare query after reopen {:.3} ms",
                    elapsed.as_secs_f64() * 1000.
                );
            }
            samples.push(elapsed);
            assert_eq!(hits.len(), expected, "{label}");
            if expected == 1 {
                assert_eq!(hits[0].event.id, target);
            }
        }
        report(label, samples);
    }
    Ok(())
}

// A new six-line viewport arrives while a warm reader looks up a rare
// source and a common one. Reconnect periodically and expire one row per
// transaction. Never classify database timings as visible suggestion times.
fn during_ingest(db: &Connection, path: &Path, target: i64) -> Result<()> {
    let mut writer = store::open(path, KEY, false)?;
    let (begin, start) = mpsc::channel::<i64>();
    let (active, ready) = mpsc::channel::<()>();
    let ingest = std::thread::spawn(move || {
        let mut writes = Vec::new();
        for batch in start {
            let at = Instant::now();
            let tx = writer.transaction().unwrap();
            let mut expired = row(0, "message", "Expired synthetic message");
            expired.at = NOW - 31 * DAY;
            let old = put(&tx, 3_000_000 + batch, expired).unwrap();
            active.send(()).unwrap();
            for i in 0..6 {
                let id = 2_000_000 + batch * 6 + i;
                let mut e = row(id, "message", "incoming synthetic line");
                e.at = NOW - 201 + batch;
                put(&tx, id, e).unwrap();
            }
            store::prune(&tx, NOW, 30).unwrap();
            assert!(store::by_id(&tx, old).unwrap().is_none());
            tx.commit().unwrap();
            writes.push(at.elapsed());
        }
        report("ingest + prune", writes);
    });
    let mut rare = Vec::new();
    let mut common = Vec::new();
    let mut restart = Vec::new();
    let mut activity = Vec::new();
    for i in 0..100 {
        begin.send(i)?;
        ready.recv()?;
        let reopened;
        let reader = if i % 5 == 0 {
            let start = Instant::now();
            reopened = store::open(path, KEY, true)?;
            restart.push(start.elapsed());
            &reopened
        } else {
            db
        };
        for j in 0..2 {
            let is_rare = (i + j) % 2 == 0;
            let query = if is_rare {
                "Find the Sequoia message"
            } else {
                "Find the tickets message"
            };
            let start = Instant::now();
            let hits = search::recall(reader, query, "", NOW, 0, false)?;
            let elapsed = start.elapsed();
            if is_rare {
                assert_eq!(hits[0].event.id, target);
                rare.push(elapsed);
            } else {
                assert_eq!(hits.len(), 3);
                assert!(
                    hits.iter()
                        .all(|h| h.event.kind == "message" && h.event.text.contains("tickets"))
                );
                common.push(elapsed);
            }
        }
        let start = Instant::now();
        let page = store::list(reader, "", "all", (0, 0), NOW, 48)?;
        activity.push(start.elapsed());
        assert_eq!(page.len(), 48);
        assert!(
            page.windows(2)
                .all(|a| (a[0].at, a[0].id) > (a[1].at, a[1].id))
        );
    }
    drop(begin);
    ingest.join().unwrap();
    report("rare during ingest", rare);
    report("common during ingest", common);
    report("read connection during ingest", restart);
    report("Activity during ingest", activity);
    Ok(())
}

#[test]
#[ignore = "bundled query plans and timings on disposable encrypted indexes"]
fn message_lookup_plans() -> Result<()> {
    for (n, pages, imports) in [(5000, 50, 0), (75000, 0, 0), (75000, 0, 924_999)] {
        let dir = Scratch::create("messages")?;
        let path = dir.0.join("fixture");
        let mut db = store::open(&path, KEY, false)?;
        let version: String = db.query_row("SELECT sqlite_version()", [], |r| r.get(0))?;
        let cipher: String = db.query_row("PRAGMA cipher_version", [], |r| r.get(0))?;
        println!(
            "SQLite {version}, SQLCipher {cipher}, {n} messages + {pages} pages + {imports} imports"
        );
        let tx = db.transaction()?;
        let target = put(&tx, 1, row(1, "message", &long("sequoia")))?;
        for i in 2..n + 2 {
            put(&tx, i, row(i, "message", &format!("tickets {i}")))?;
        }
        for i in n + 2..n + pages + 2 {
            put(&tx, i, row(i, "page", &format!("message sequoia {i}")))?;
        }
        tx.commit()?;
        // Imported history is independent of the screen cap. Use a skewed
        // backlog with both rare and common matches outside the requested lane.
        for first in (0..imports).step_by(2000) {
            let tx = db.transaction()?;
            for i in first..(first + 2000).min(imports) {
                let mut item = sample(i + 2, NOW);
                item.at = NOW - 1_000_000_000 + 900 * i;
                if item.source == "screen" {
                    item.source = "codex".into();
                    item.app = "Codex".into();
                    item.kind = "prompt".into();
                    item.url.clear();
                    item.text = if i % 1001 == 0 {
                        "Find my Sequoia message"
                    } else {
                        "Find the tickets message"
                    }
                    .into();
                }
                put(&tx, i + 100_000, item)?;
            }
            tx.commit()?;
        }
        assert_eq!(count(&db)?, 1 + n + pages + imports);
        compare_plans(&db)?;
        timed_lookups(&store::open(&path, KEY, true)?, target)?;
        db.execute_batch("ANALYZE")?;
        println!("after ANALYZE");
        // The unbound EXPLAIN plan can differ from the actual execution.
        // The dense fixture has 48 adjacent permitted rows at both cursors.
        for before in [0, NOW - 86_400_000] {
            let (query, _) = store::history_query(&db, "", "all", false, before, NOW)?;
            let mut stmt = db.prepare(&format!("SELECT {} {query}", store::COLUMNS))?;
            let rows = stmt
                .query_map(params![before, 0, "", NOW, 48, 0, "", 0], store::event)?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            assert_eq!(rows.len(), 48);
            let steps = stmt.get_status(rusqlite::StatementStatus::VmStep);
            println!("Activity 48 before {before}: {steps} steps");
            assert!(steps < 15_000, "Activity read scanned beyond a dense page");
        }
        compare_plans(&db)?;
        // Keep the rare source live through pressure. screen_retention_boundary
        // separately verifies eviction without a pin.
        db.execute("UPDATE events SET pinned=1 WHERE id=?", [target])?;
        drop(db);
        println!(
            "Before ingest {:.2} MiB",
            fs::metadata(&path)?.len() as f64 / 1048576.
        );
        let db = store::open(&path, KEY, true)?;
        timed_lookups(&db, target)?;
        during_ingest(&db, &path, target)?;
        let mut writer = store::open(&path, KEY, false)?;
        let mut named = row(1, "message", "Fiora · Preview");
        named.at = NOW - 1;
        let name = put(&writer, 91_000, named)?;
        let exact = "Find the WhatsApp message from Fiora";
        assert_eq!(
            search::recall(&db, exact, "", NOW, 0, false)?[0].event.id,
            name
        );
        let started = Instant::now();
        let mut settings = store::prefs(&db)?;
        settings.paused = true;
        store::configure(&mut writer, settings.clone(), NOW)?;
        assert!(search::recall(&db, exact, "", NOW, 0, false)?.is_empty());
        settings.paused = false;
        store::configure(&mut writer, settings.clone(), NOW + 1)?;
        assert_eq!(
            search::recall(&db, exact, "", NOW, 0, false)?[0].event.id,
            name
        );
        println!("Pause, resume and reread {:?}", started.elapsed());
        store::forget(&writer, name)?;
        assert!(search::recall(&db, exact, "", NOW, 0, false)?.is_empty());
        let start = Instant::now();
        settings.visible_text = false;
        store::configure(&mut writer, settings, NOW + 2)?;
        assert!(search::recall(&db, "Find the Sequoia message", "", NOW, 0, false)?.is_empty());
        let again = store::open(&path, KEY, true)?;
        assert!(search::recall(&again, "Find the Sequoia message", "", NOW, 0, false)?.is_empty());
        assert!(store::by_id(&again, target)?.is_none_or(|e| e.text.is_empty()));
        println!(
            "Visible text revoked, including pinned source and reopened reader {:?}",
            start.elapsed()
        );
        let start = Instant::now();
        store::clear(&mut writer, NOW + 3)?;
        assert_eq!(count(&db)?, 0);
        assert_eq!(count(&store::open(&path, KEY, true)?)?, 0);
        println!("Cleared and reopened {:?}", start.elapsed());
        assert!(search::recall(&db, "Find the Sequoia message", "", NOW, 0, false)?.is_empty());
    }
    Ok(())
}
