//! An opt-in, bounded decision trail. No foreign keys to history, no free text,
//! and no joins to events, search, training, or agent tools.
use crate::{Preferences, Result, json, num, store};
use rusqlite::{Connection, OpenFlags, TransactionBehavior, params};
use serde::Deserialize;
use serde_json::Value;
use std::path::Path;
use std::time::Duration;

const LIMIT: i64 = 100_000;

pub fn install(db: &Connection) -> Result<()> {
    db.execute_batch(
        "CREATE TABLE IF NOT EXISTS review_log(
            seq INTEGER PRIMARY KEY, at INTEGER NOT NULL, episode INTEGER NOT NULL,
            channel TEXT NOT NULL, client TEXT NOT NULL, action TEXT NOT NULL,
            refs INTEGER NOT NULL, slots INTEGER NOT NULL, ms INTEGER NOT NULL
         );
         CREATE INDEX IF NOT EXISTS review_time ON review_log(at);",
    )?;
    Ok(())
}

// The key has already been validated by store::open. Opening an existing
// database only, without schema or settings writes, keeps hooks out of setup.
pub fn writer(path: &Path, key: &str) -> Result<Connection> {
    let db = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    db.busy_timeout(Duration::from_millis(40))?;
    db.execute_batch(&format!(
        "PRAGMA key=\"x'{key}'\"; PRAGMA temp_store=MEMORY;
         PRAGMA cache_size=-128; PRAGMA synchronous=NORMAL; PRAGMA secure_delete=ON;"
    ))?;
    Ok(db)
}

pub fn boundary(db: &Connection, now: i64) -> Result<()> {
    store::set(db, "review_since", &now.to_string())
}

pub fn clear(db: &Connection, now: i64) -> Result<()> {
    db.execute("DELETE FROM review_log", [])?;
    boundary(db, now)
}

fn floor(now: i64, days: i64) -> i64 {
    now - days.clamp(1, 30) * store::DAY
}

pub fn expire(db: &Connection, now: i64, days: i64) -> Result<()> {
    db.execute("DELETE FROM review_log WHERE at < ?", [floor(now, days)])?;
    Ok(())
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Observation {
    at: i64,
    episode: i64,
    channel: String,
    client: String,
    action: String,
    refs: i64,
    slots: i64,
    ms: i64,
}

impl Observation {
    fn valid(&self, agent: bool) -> bool {
        let action = self.action.as_str();
        let kind = match self.channel.as_str() {
            "agent" => matches!(
                action,
                "search" | "fetch" | "searchDenied" | "fetchDenied" | "save" | "saveDenied"
            ),
            "hook" => matches!(
                action,
                "provided" | "skipped" | "alreadyPresent" | "hookError"
            ),
            "setup" if !agent => matches!(action, "started" | "practiced" | "completed"),
            "typing" | "voice" | "manual" if !agent => matches!(
                action,
                "offer"
                    | "tab"
                    | "manual"
                    | "automatic"
                    | "attempt"
                    | "verified"
                    | "unverified"
                    | "failed"
                    | "retry"
                    | "retryVerified"
                    | "retryUnverified"
                    | "undo"
                    | "dismiss"
                    | "edit"
                    | "timeout"
                    | "choose"
                    | "remove"
                    | "swap"
                    | "add"
                    | "routeAuto"
                    | "routeManual"
                    | "routeChoice"
                    | "noMatch"
                    | "openReview"
                    | "askClaude"
                    | "claudeAnswered"
                    | "claudeTimeout"
                    | "claudeRefused"
            ),
            _ => false,
        };
        kind && matches!(
            self.client.as_str(),
            "codex" | "claude" | "terminal" | "editor" | "other"
        ) && (1..=9_007_199_254_740_991).contains(&self.episode)
            && (0..=64).contains(&self.refs)
            && (0..=65535).contains(&self.slots)
            && (0..=600_000).contains(&self.ms)
    }
}

pub fn record(db: &mut Connection, r: &Value, now: i64, agent: bool) -> Result<Value> {
    let row: Observation = serde_json::from_value(r["event"].clone())?;
    if !row.valid(agent) {
        return Err("Invalid local review event.".into());
    }
    if agent && !store::prefs(db)?.daily_review {
        return Ok(json!(false));
    }
    // Consent and the timestamp boundary are checked under the same lock
    // as the insert. A late reply cannot restore data after pause or Clear.
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let p = store::prefs(&tx)?;
    let since = store::value(&tx, "review_since")?
        .and_then(|v| v.parse().ok())
        .unwrap_or(i64::MAX);
    if !p.daily_review
        || p.paused
        || (row.channel == "agent" && !p.mcp)
        || (row.channel == "hook" && !p.hooks)
        || row.at < floor(now, p.days)
        || row.at > now
        || row.at < since
        // The app serializes its own events with settings changes. A separate
        // client can race that boundary within a single millisecond.
        || (agent && row.at == since)
    {
        return Ok(json!(false));
    }
    tx.execute("INSERT INTO review_log(at,episode,channel,client,action,refs,slots,ms) VALUES(?,?,?,?,?,?,?,?)",
        params![row.at, row.episode, row.channel, row.client, row.action, row.refs, row.slots, row.ms])?;
    let last = tx.last_insert_rowid();
    if last > LIMIT {
        tx.execute("DELETE FROM review_log WHERE seq<=?", [last - LIMIT])?;
    }
    tx.commit()?;
    Ok(json!(true))
}

// Local midnight boundaries are supplied by Calendar, including 23/25-hour
// days. Avoid an unbounded allocation or reading past the initial snapshot.
pub fn day(db: &Connection, p: &Preferences, r: &Value, now: i64) -> Result<Value> {
    let (from, until, after) = (num(r, "from"), num(r, "until"), num(r, "after"));
    if from < 0 || until <= from || until - from > 26 * 3_600_000 || after < 0 {
        return Err("Choose one local day.".into());
    }
    if !p.daily_review {
        return Ok(json!([]));
    }
    // Let SQLite find a sparse day by date. Once a page is full, seek in
    // insertion order. Re-sorting every matching timestamp for every page
    // makes dense days quadratic, and callbacks may arrive out of time order.
    let plan = if after == 0 { "" } else { "NOT INDEXED" };
    let mut statement = db.prepare_cached(&format!(
        "SELECT seq,at,episode,channel,client,action,refs,slots,ms FROM review_log {plan}
         WHERE at>=?1 AND at<?2 AND seq>?3 AND at<=?4 ORDER BY seq LIMIT 512",
    ))?;
    let rows = statement.query_map(params![from.max(floor(now, p.days)), until, after, now], |row| {
        Ok(json!({
            "seq": row.get::<_,i64>(0)?, "at": row.get::<_,i64>(1)?, "episode": row.get::<_,i64>(2)?,
            "channel": row.get::<_,String>(3)?, "client": row.get::<_,String>(4)?, "action": row.get::<_,String>(5)?,
            "refs": row.get::<_,i64>(6)?, "slots": row.get::<_,i64>(7)?, "ms": row.get::<_,i64>(8)?
        }))
    })?.collect::<rusqlite::Result<Vec<_>>>()?;
    Ok(Value::Array(rows))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::dispatch;

    const T: i64 = 1_767_484_800_000;
    fn db() -> Connection {
        store::open(Path::new(":memory:"), &"7".repeat(64), false).unwrap()
    }
    fn enabled() -> Preferences {
        Preferences {
            daily_review: true,
            mcp: true,
            hooks: true,
            ..Preferences::default()
        }
    }
    fn event(at: i64) -> Value {
        json!({"op":"reviewRecord", "event":{"episode": 17,"at":at,"channel":"typing","client":"codex","action":"offer","slots":3,"refs":2,"ms":184}})
    }
    fn total(db: &Connection) -> i64 {
        db.query_row("SELECT count(*) FROM review_log", [], |row| row.get(0))
            .unwrap()
    }

    #[test]
    fn opt_in_boundaries_and_stale_callbacks() -> Result<()> {
        let mut db = db();
        assert_eq!(record(&mut db, &event(T), T, false)?, false);
        let mut prefs = enabled();
        store::configure(&mut db, prefs.clone(), T)?;
        assert_eq!(record(&mut db, &event(T + 1), T + 1, false)?, true);
        prefs.paused = true;
        store::configure(&mut db, prefs.clone(), T + 2)?;
        assert_eq!(record(&mut db, &event(T + 3), T + 3, false)?, false);
        prefs.paused = false;
        store::configure(&mut db, prefs.clone(), T + 4)?;
        assert_eq!(record(&mut db, &event(T + 1), T + 5, false)?, false);
        assert_eq!(total(&db), 1);
        store::clear(&mut db, T + 6)?;
        assert_eq!(total(&db), 0);
        assert_eq!(record(&mut db, &event(T + 5), T + 7, false)?, false);
        assert_eq!(record(&mut db, &event(T + 8), T + 8, false)?, true);
        prefs.daily_review = false;
        store::configure(&mut db, prefs, T + 9)?;
        assert_eq!(total(&db), 0);
        store::configure(&mut db, enabled(), T + 10)?;
        assert_eq!(record(&mut db, &event(T + 8), T + 11, false)?, false);
        Ok(())
    }

    #[test]
    fn no_free_text_or_privilege_escalation() -> Result<()> {
        let mut db = db();
        let mut prefs = enabled();
        store::configure(&mut db, prefs.clone(), T)?;
        for (key, value) in [
            ("query", json!("private message")),
            ("client", json!("Alice's project")),
            ("action", json!("https://example.org")),
            ("slots", json!(65536)),
            ("refs", json!(1024)),
            ("episode", json!(-1)),
            ("ms", json!(-1)),
        ] {
            let mut bad = event(T);
            bad["event"][key] = value;
            assert!(record(&mut db, &bad, T, false).is_err());
        }
        assert!(record(&mut db, &event(T), T, true).is_err());
        assert_eq!(total(&db), 0);
        let mut agent = event(T);
        agent["event"]["channel"] = json!("agent");
        agent["event"]["action"] = json!("search");
        assert_eq!(record(&mut db, &agent, T, true)?, false);
        agent["event"]["at"] = json!(T + 1);
        assert_eq!(record(&mut db, &agent, T + 1, true)?, true);
        prefs.mcp = false;
        store::configure(&mut db, prefs, T + 2)?;
        assert_eq!(record(&mut db, &agent, T + 2, true)?, false);
        assert_eq!(total(&db), 1);
        assert_eq!(
            db.query_row("SELECT count(*) FROM events", [], |r| r.get::<_, i64>(0))?,
            0
        );
        assert_eq!(
            db.query_row("SELECT count(*) FROM words", [], |r| r.get::<_, i64>(0))?,
            0
        );
        Ok(())
    }

    #[test]
    fn late_agent_records_on_page_boundaries() -> Result<()> {
        let mut db = db();
        let prefs = enabled();
        store::configure(&mut db, prefs.clone(), T)?;
        let mut late = event(T + 1);
        late["event"]["channel"] = json!("agent");
        late["event"]["action"] = json!("search");
        for i in 0..1024 {
            record(&mut db, &event(T + 25), T + 30, false)?;
            if i == 511 {
                record(&mut db, &late, T + 30, true)?;
            }
        }
        let mut r = json!({"from": T, "until": T+100, "after": 0});
        for page in 0..3 {
            let rows = day(&db, &prefs, &r, T + 50)?;
            let batch = rows.as_array().unwrap();
            assert_eq!(batch.len(), if page == 2 { 1 } else { 512 });
            for (offset, row) in batch.iter().enumerate() {
                assert_eq!(row["seq"], page * 512 + offset + 1);
            }
            if page == 1 {
                assert_eq!(batch[0]["action"], "search");
            }
            r["after"] = batch.last().unwrap()["seq"].clone();
        }
        Ok(())
    }

    #[test]
    fn calendar_pages_limits_aging_and_reset() -> Result<()> {
        let mut db = db();
        let prefs = enabled();
        store::configure(&mut db, prefs.clone(), T)?;
        for i in 0..513 {
            record(&mut db, &event(T + i), T + i, false)?;
        }
        let query = json!({"from": T,"until": T+25*3_600_000});
        let first = day(&db, &prefs, &query, T + 513)?;
        assert_eq!(first.as_array().unwrap().len(), 512);
        let mut second = query.clone();
        second["after"] = first[511]["seq"].clone();
        assert_eq!(
            day(&db, &prefs, &second, T + 513)?
                .as_array()
                .unwrap()
                .len(),
            1
        );
        assert!(
            day(
                &db,
                &prefs,
                &json!({"from":T,"until":T+27*3_600_000}),
                T + 513
            )
            .is_err()
        );
        let next = T + 23 * 3_600_000;
        record(&mut db, &event(next), next, false)?;
        assert_eq!(
            day(&db, &prefs, &json!({"from":T+512,"until":next}), next)?
                .as_array()
                .unwrap()
                .len(),
            1
        );
        expire(&db, T + store::DAY + 512, 1)?;
        assert_eq!(total(&db), 2);
        expire(&db, next + 31 * store::DAY, 365)?;
        assert_eq!(total(&db), 0);
        record(&mut db, &event(T), T, false)?;
        db.execute("UPDATE review_log SET seq=?", [LIMIT])?;
        db.execute("INSERT INTO review_log SELECT 1,at,episode,channel,client,action,refs,slots,ms FROM review_log",[])?;
        record(&mut db, &event(T), T, false)?;
        assert_eq!(total(&db), 2);
        assert_eq!(dispatch(&mut db, json!({"op":"reviewReset"}))?, true);
        assert_eq!(total(&db), 0);
        assert!(store::prefs(&db)?.daily_review);
        Ok(())
    }
}
