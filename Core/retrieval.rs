//! Synthetic visibility and retrieval boundaries. Never open an installed index.
use super::*;

#[path = "source_plans.rs"]
mod source_plans;

const NOW: i64 = 1_797_105_600_000;

fn row(i: i64, kind: &str, body: &str) -> Event {
    let (source, app) = match kind {
        "message" => ("screen", "WhatsApp"),
        "mail" => ("screen", "Mail"),
        "prompt" => ("codex", "Codex"),
        "voice" => ("recall", "Codex"),
        "note" => ("recall", "Athren Recall"),
        _ => ("screen", "Chrome"),
    };
    Event {
        at: NOW - 2 * DAY + i * 2000,
        kind: kind.into(),
        app: app.into(),
        title: if kind == "page" { "Docs" } else { "Inbox" }.into(),
        source: source.into(),
        url: if matches!(kind, "page" | "note") {
            format!("https://example.test/{i}")
        } else {
            String::new()
        },
        text: body.into(),
        ..Default::default()
    }
}

fn put(db: &Connection, i: i64, e: Event) -> Result<i64> {
    store::insert(db, &e, &i.to_string(), None)?.ok_or_else(|| "Fixture insert failed".into())
}

fn long(topic: &str) -> String {
    let padding = (0..84)
        .map(|i| format!("w{i}"))
        .collect::<Vec<_>>()
        .join(" ");
    format!("{topic} {padding}")
}

#[test]
fn agent_intersection_keeps_authorized_evidence_and_rechecks_grants() -> Result<()> {
    let mut matched = Vec::new();
    let scope = "/fixtures/Demo";
    let query = "sequoia release audit";
    for n in [99, 100, 150, 1000] {
        let mut db = store::open(Path::new(":memory:"), KEY, false)?;
        let prefs = Preferences {
            mcp: true,
            scope: scope.into(),
            ..Default::default()
        };
        store::configure(&mut db, prefs, NOW)?;
        // Notes still need a share; recorded pages no longer do (by design).
        let target = put(&db, 1, row(1, "note", &long(query)))?;
        for i in 2..n + 2 {
            put(&db, i, row(i, "note", &format!("sequoia {i}")))?;
        }
        db.execute("UPDATE events SET shared=1", [])?;
        for i in n + 2..n + 402 {
            put(&db, i, row(i, "note", &format!("release audit {i}")))?;
        }
        let search = json!({"op":"agentSearch","query":query,"project":scope,"session":true});
        let mut call = |r: Value| -> Result<Value> {
            let p = store::prefs(&db)?;
            collection::perform(&mut db, &p, &r, NOW)
        };
        let result = call(search.clone())?;
        let hits = result["hits"].as_array().unwrap();
        assert!(hits.iter().all(|h| h["id"] == target));
        let fetch = json!({"op":"agentFetch","project":scope,"id":target,"session":true,"grant":result["grant"]});
        if hits.len() == 1 {
            matched.push(n);
            assert_eq!(call(fetch.clone())?["url"], "https://example.test/1");
        }
        assert_eq!(call(json!({"op":"share","id":target}))?, true);
        assert!(call(fetch.clone()).is_err());
        assert_eq!(call(search.clone())?["hits"], json!([]));
        assert_eq!(call(json!({"op":"share","id":target}))?, true);
        assert!(call(fetch).is_err());
        let fresh = call(search.clone())?;
        store::forget(&db, target)?;
        let r = json!({"op":"agentFetch","project":scope,"id":target,"session":true,"grant":fresh["grant"]});
        assert!(dispatch(&mut db, r).is_err());
    }
    println!("agent all-term target with one-term distractors: {matched:?}");
    assert_eq!(matched, [99, 100, 150, 1000]);
    Ok(())
}

#[test]
fn noisy_agent_lookup_keeps_coverage_scope_and_private_sources_separate() -> Result<()> {
    let mut db = store::open(Path::new(":memory:"), KEY, false)?;
    let p = Preferences {
        scope: "/fixtures/Demo".into(),
        mcp: true,
        ..Default::default()
    };
    store::configure(&mut db, p.clone(), NOW)?;
    let q = "sequoia release audit";
    let target = put(&db, 1, row(1, "note", "sequoia release"))?;
    // A recorded chat is readable (by design), named without its words.
    let chat = put(&db, 2, row(2, "message", q))?;
    let mut foreign = row(3, "note", q);
    foreign.project = "/fixtures/Other".into();
    put(&db, 3, foreign)?;
    db.execute("UPDATE events SET shared=1", [])?;
    put(&db, 4, row(4, "note", q))?;
    let mut private = row(5, "page", q);
    private.title = "Docs - Incognito".into();
    put(&db, 5, private)?;
    let r = json!({"op":"agentSearch","project":p.scope,"query":q});
    let hits = collection::perform(&mut db, &p, &r, NOW)?;
    let mut ids: Vec<i64> = hits
        .as_array()
        .unwrap()
        .iter()
        .map(|h| h["id"].as_i64().unwrap())
        .collect();
    ids.sort();
    assert_eq!(ids, [target, chat], "{hits}");
    assert!(!hits.to_string().contains("audit"), "{hits}");
    for id in [3, 4, 5] {
        let fetch = json!({"op":"agentFetch","project":p.scope,"id":id});
        assert!(collection::perform(&mut db, &p, &fetch, NOW).is_err());
    }
    Ok(())
}

#[test]
fn seen_counts_eligible_urls_instead_of_revisits() -> Result<()> {
    let mut matched = Vec::new();
    for n in [399, 400, 401, 5000] {
        let db = store::open(Path::new(":memory:"), KEY, false)?;
        let target = put(&db, 1, row(1, "page", "Distinctive artifact"))?;
        for i in 2..n + 2 {
            let mut visit = row(i, "page", "Other visit");
            visit.url = format!("https://example.test/churn{}", i % 2);
            visit.at = NOW - 1; // ties across every page boundary
            put(&db, i, visit)?;
        }
        let seen = search::seen(&db, "that page", NOW, NOW)?;
        if seen.iter().any(|e| e.id == target) {
            matched.push(n);
        }
        let recalled = search::recall(&db, "Find that page about Distinctive", "", NOW, 0, false)?;
        assert!(recalled.iter().any(|h| h.event.id == target));
        let mut disabled = row(1, "page", "Disabled copy");
        disabled.source = "browser".into();
        disabled.at = NOW;
        put(&db, n + 2, disabled)?;
        let eligible = search::seen(&db, "that page", NOW, NOW)?;
        assert_eq!(
            eligible.iter().map(|e| e.id).collect::<Vec<_>>(),
            [n + 1, n, target]
        );
    }
    println!("distinct target in seen after revisits: {matched:?}");
    assert_eq!(matched, [399, 400, 401, 5000]);
    Ok(())
}
