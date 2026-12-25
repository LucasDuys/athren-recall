use crate::{Event, Preferences, Result, privacy, search};
use chrono::{Datelike, Local, NaiveDate, NaiveDateTime, NaiveTime, TimeDelta, TimeZone};
use rusqlite::{Connection, OptionalExtension, params};
use std::collections::HashMap;
use std::hash::{DefaultHasher, Hash, Hasher};
use std::path::Path;
use std::time::{Duration, Instant};

const SCHEMA: i64 = 6;
// Only the upgrader and prompt-boundary check read v1 identifiers.
pub const V1_PRODUCT: &str = "Spool";
pub const V1_MARKER: &str = "[Spool references";
pub const DAY: i64 = 86_400_000;
// Keep each OR expression a single predicate so SQLite uses the matching partial
// index rather than merging separate kind/source scans and sorting all visits.
const GALLERY: &str =
    "(source='library' OR kind IN ('clip','post','note') OR kind='page' AND pinned=1) IS TRUE";
const VISIT: &str = "(kind='post' OR kind='page' AND pinned=1) IS TRUE";
pub const COLUMNS: &str = "e.id,e.at,e.kind,e.app,e.title,e.text,e.url,e.project,e.source,e.pinned,e.rejected,e.shared,e.uses,e.parent";
pub fn event(row: &rusqlite::Row) -> rusqlite::Result<Event> {
    Ok(Event {
        id: row.get(0)?,
        at: row.get(1)?,
        kind: row.get(2)?,
        app: row.get(3)?,
        title: row.get(4)?,
        text: row.get(5)?,
        url: row.get(6)?,
        project: row.get(7)?,
        source: row.get(8)?,
        pinned: row.get(9)?,
        rejected: row.get(10)?,
        shared: row.get(11)?,
        uses: row.get(12)?,
        parent: row.get(13)?,
    })
}

const DELETE_TRIGGER: &str = "CREATE TRIGGER IF NOT EXISTS del AFTER DELETE ON events BEGIN
    INSERT INTO words(words,rowid,terms) VALUES('delete',old.id,old.terms); END;";

const UPDATE_TRIGGER: &str =
    "CREATE TRIGGER IF NOT EXISTS upd AFTER UPDATE OF terms ON events BEGIN
    INSERT INTO words(words,rowid,terms) VALUES('delete',old.id,old.terms);
    INSERT INTO words(rowid,terms) VALUES(new.id,new.terms); END;";

pub fn open(path: &Path, key: &str, read_only: bool) -> Result<Connection> {
    if key.len() != 64 || !key.bytes().all(|c| c.is_ascii_hexdigit()) {
        return Err("A 32-byte local key is required.".into());
    }
    let db = if read_only {
        Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?
    } else {
        Connection::open(path)?
    };
    db.busy_timeout(Duration::from_millis(900))?;
    db.execute_batch(&format!("PRAGMA key=\"x'{key}'\";"))?;
    let _: String = db.query_row("PRAGMA cipher_version", [], |r| r.get(0))?;
    if read_only {
        db.execute_batch(
            "PRAGMA query_only=ON; PRAGMA temp_store=MEMORY; PRAGMA cache_size=-1024;",
        )?;
        if db.query_row("PRAGMA user_version", [], |row| row.get::<_, i64>(0))? != SCHEMA {
            return Err("Open the current Athren Recall app to update local storage.".into());
        }
        return Ok(db);
    }
    db.execute_batch("PRAGMA temp_store=MEMORY; PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL;
        PRAGMA secure_delete=ON; PRAGMA cache_size=-2048; PRAGMA journal_size_limit=4194304; PRAGMA foreign_keys=ON;")?;
    if db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? == 0 {
        db.execute_batch(&format!("BEGIN IMMEDIATE;
          CREATE TABLE IF NOT EXISTS events (
            id INTEGER PRIMARY KEY AUTOINCREMENT, at INTEGER NOT NULL, kind TEXT NOT NULL, app TEXT NOT NULL,
            title TEXT NOT NULL, text TEXT NOT NULL, url TEXT NOT NULL, project TEXT NOT NULL, source TEXT NOT NULL,
            pinned INTEGER NOT NULL DEFAULT 0, rejected INTEGER NOT NULL DEFAULT 0,shared INTEGER NOT NULL DEFAULT 0,uses INTEGER NOT NULL DEFAULT 0,terms TEXT NOT NULL, identity TEXT UNIQUE NOT NULL, parent INTEGER REFERENCES events(id) ON DELETE CASCADE
          );
          CREATE INDEX IF NOT EXISTS timeline ON events(at DESC,id DESC);
          CREATE INDEX IF NOT EXISTS origin ON events(source,at);
          CREATE INDEX IF NOT EXISTS by_kind ON events(kind,at);
          CREATE INDEX IF NOT EXISTS derived ON events(parent);
          CREATE VIRTUAL TABLE IF NOT EXISTS words USING fts5(terms,content=events,content_rowid=id,tokenize='unicode61 remove_diacritics 2');
          INSERT INTO words(words,rank) VALUES('secure-delete',1);
          CREATE TRIGGER IF NOT EXISTS ins AFTER INSERT ON events BEGIN
            INSERT INTO words(rowid,terms) VALUES(new.id,new.terms); END;
          {DELETE_TRIGGER}
          {UPDATE_TRIGGER}
          CREATE TABLE IF NOT EXISTS details (id INTEGER PRIMARY KEY REFERENCES events(id) ON DELETE CASCADE, data TEXT NOT NULL);
          CREATE TABLE IF NOT EXISTS options (k TEXT PRIMARY KEY, v TEXT NOT NULL);
          CREATE TABLE IF NOT EXISTS forgotten (identity TEXT PRIMARY KEY, at INTEGER NOT NULL);
          CREATE TABLE IF NOT EXISTS pauses (start INTEGER PRIMARY KEY, stop INTEGER);
          PRAGMA user_version=1; COMMIT;"))?;
    }
    if db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? == 1 {
        db.execute_batch(
            "BEGIN IMMEDIATE;
          CREATE TABLE IF NOT EXISTS attached (
            prompt INTEGER REFERENCES events(id) ON DELETE CASCADE,
            source INTEGER REFERENCES events(id) ON DELETE CASCADE,
            PRIMARY KEY(prompt,source)
          );
          CREATE INDEX IF NOT EXISTS links_back ON attached(source);
          PRAGMA user_version=2; COMMIT;",
        )?;
    }
    if db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? == 2 {
        db.execute_batch("BEGIN IMMEDIATE;")?;
        for column in ["rejected", "shared", "uses"] {
            if !db.query_row(
                "SELECT EXISTS(SELECT 1 FROM pragma_table_info('events') WHERE name=?)",
                [column],
                |r| r.get::<_, bool>(0),
            )? {
                db.execute_batch(&format!(
                    "ALTER TABLE events ADD COLUMN {column} INTEGER NOT NULL DEFAULT 0;"
                ))?;
            }
        }
        db.execute_batch(&format!("{UPDATE_TRIGGER}
            CREATE TABLE IF NOT EXISTS details (id INTEGER PRIMARY KEY REFERENCES events(id) ON DELETE CASCADE,data TEXT NOT NULL);
            CREATE TABLE IF NOT EXISTS aliases (identity TEXT PRIMARY KEY, target INTEGER NOT NULL REFERENCES events(id) ON DELETE CASCADE);
            CREATE INDEX IF NOT EXISTS linked ON aliases(target);
            UPDATE events SET shared=0;
            PRAGMA user_version=3; COMMIT;"))?;
    }
    if db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? == 3 {
        db.execute_batch(
            "BEGIN IMMEDIATE;
            ALTER TABLE attached ADD COLUMN cue TEXT NOT NULL DEFAULT '';
            CREATE TRIGGER IF NOT EXISTS unuse AFTER DELETE ON attached BEGIN
                UPDATE events SET uses=max(0,uses-1) WHERE id=old.source;
            END;
            PRAGMA user_version=4; COMMIT;",
        )?;
    }
    if db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? == 4 {
        reconcile_chat_visits(&db)?;
    }
    if db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? == 5 {
        upgrade_local_references(&db)?;
    }
    if db.query_row("PRAGMA user_version", [], |r| r.get::<_, i64>(0))? != SCHEMA {
        return Err("Open a compatible version of Athren Recall for this library.".into());
    }
    db.execute_batch(&format!(
        "CREATE INDEX IF NOT EXISTS gallery ON events(at DESC,id DESC,kind,url) WHERE rejected=0 AND {GALLERY};
         CREATE INDEX IF NOT EXISTS visits ON events(url,pinned DESC,at DESC,id DESC) WHERE rejected=0 AND {VISIT};
         CREATE INDEX IF NOT EXISTS clip_cover ON events(url,project,at DESC,id DESC)
            WHERE kind='clip' AND source='screen' AND rejected=0;
         CREATE INDEX IF NOT EXISTS threads ON events(url,at DESC) WHERE kind='message' AND url!='';
         CREATE INDEX IF NOT EXISTS saved ON events(at DESC,id DESC) WHERE pinned=1;
         CREATE INDEX IF NOT EXISTS activity ON events(at,kind,pinned) WHERE source NOT IN ('library','memory') AND rejected=0;
         CREATE TRIGGER IF NOT EXISTS agent_grants AFTER UPDATE OF shared ON events WHEN old.shared!=new.shared BEGIN
           INSERT INTO options VALUES('agent_generation',hex(randomblob(16))) ON CONFLICT(k) DO UPDATE SET v=excluded.v;
         END;
         CREATE TRIGGER IF NOT EXISTS agent_forgotten AFTER DELETE ON events WHEN old.shared=1 BEGIN
           INSERT INTO options VALUES('agent_generation',hex(randomblob(16))) ON CONFLICT(k) DO UPDATE SET v=excluded.v;
         END;
         CREATE TRIGGER IF NOT EXISTS agent_renamed AFTER UPDATE OF title ON events
             WHEN old.shared=1 AND new.shared=1 AND old.title!=new.title BEGIN
           UPDATE events SET shared=0 WHERE id=new.id;
         END;
         CREATE TRIGGER IF NOT EXISTS agent_settings AFTER UPDATE OF v ON options WHEN old.k='preferences' AND old.v!=new.v BEGIN
           INSERT INTO options VALUES('agent_generation',hex(randomblob(16))) ON CONFLICT(k) DO UPDATE SET v=excluded.v;
         END;"
    ))?;
    crate::evaluation::install(&db)?;
    // Old browser captures have no trustworthy private-window signal. Keep
    // them inspectable in Activity, without treating them as public evidence.
    // events.id is AUTOINCREMENT, including after Clear or clock changes.
    db.execute(
        "INSERT OR IGNORE INTO options(k,v) SELECT 'unverified_web_through',CAST(COALESCE(MAX(id),0) AS TEXT) FROM events",
        [],
    )?;
    // Build 61 and older kept the newest 75,000 screen items, whatever his days: from the oldest of those it is complete.
    db.execute(
        "INSERT OR IGNORE INTO options(k,v) SELECT 'trimmed',CAST(COALESCE((SELECT at FROM events WHERE source='screen'
           ORDER BY at DESC,id DESC LIMIT 1 OFFSET ?),0) AS TEXT) WHERE NOT EXISTS(SELECT 1 FROM options WHERE k='trimmed')",
        [SCREEN_KEPT - 1],
    )?;
    fold_terminal_redraws(&db)?;
    Ok(db)
}

// Older builds recorded every animation frame of a CLI title as a visit.
// Retain the original rows under the first visit so forgetting it also removes
// the redundant frames. Never fold actions, linked evidence or curated entries.
pub(super) fn fold_terminal_redraws(db: &Connection) -> Result<()> {
    if db.query_row(
        "SELECT EXISTS(SELECT 1 FROM options WHERE k='terminal_redraws_v2')",
        [],
        |row| row.get::<_, bool>(0),
    )? {
        return Ok(());
    }
    let tx = db.unchecked_transaction()?;
    let mut duplicates = Vec::new();
    {
        let mut stmt = tx.prepare(
            "SELECT id,at,app, CASE WHEN kind='focus' AND url='' AND text='' AND pinned=0
             AND rejected=0 AND shared=0 AND uses=0 AND parent IS NULL
             AND lower(app) IN ('ghostty','terminal','cmux','iterm2','warp','wezterm','alacritty','kitty')
             THEN title END FROM events WHERE source='screen' ORDER BY at,id")?;
        let mut rows = stmt.query([])?;
        let mut previous = None;
        let mut first = 0;
        let mut second = 0;
        while let Some(row) = rows.next()? {
            let Some(title) = row.get::<_, Option<String>>(3)? else {
                previous = None;
                continue;
            };
            let id: i64 = row.get(0)?;
            let at: i64 = row.get(1)?;
            let app: String = row.get(2)?;
            // Braille spinners, and Claude Code's ◐◑◒◓ and ✢-✿ title glyphs.
            let stable = match title.chars().next() {
                Some(
                    c @ ('\u{2800}'..='\u{28ff}'
                    | '\u{25d0}'..='\u{25d3}'
                    | '\u{2722}'..='\u{273f}'),
                ) if title[c.len_utf8()..].starts_with(char::is_whitespace) => {
                    title[c.len_utf8()..].trim_start()
                }
                _ => title.as_str(),
            };
            let key = (app, stable.to_owned());
            if previous
                .as_ref()
                .is_some_and(|(last, prior)| at.saturating_sub(*last) <= 120_000 && prior == &key)
            {
                // Require a burst of three. A quick switch away and back is still a visit.
                if second == 0 {
                    second = id;
                } else {
                    if second > 0 {
                        duplicates.push((first, second));
                        second = -1;
                    }
                    duplicates.push((first, id));
                }
            } else {
                first = id;
                second = 0;
            }
            previous = Some((at, key));
        }
    }
    {
        let mut fold = tx.prepare(
            "UPDATE events SET kind='redraw',parent=?1,terms='' WHERE id=?2
            AND NOT EXISTS(SELECT 1 FROM events WHERE parent=?2)
            AND NOT EXISTS(SELECT 1 FROM attached WHERE source=?2)",
        )?;
        for pair in duplicates {
            fold.execute(pair)?;
        }
    }
    tx.execute(
        "INSERT OR IGNORE INTO options(k,v) VALUES('terminal_redraws_v2','1')",
        [],
    )?;
    tx.commit()?;
    Ok(())
}

fn upgrade_local_references(db: &Connection) -> Result<()> {
    let tx = db.unchecked_transaction()?;
    let old = V1_PRODUCT.to_ascii_lowercase();
    // Keep event identities, links, user text, pins and exclusions intact.
    let mut last = 0;
    loop {
        let mut select = tx.prepare_cached(&format!(
            "SELECT {COLUMNS} FROM events e WHERE id>?1 AND source=?2 AND app=?3 ORDER BY id LIMIT 128"
        ))?;
        let rows = select
            .query_map(params![last, old, V1_PRODUCT], event)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        if rows.is_empty() {
            break;
        }
        for mut item in rows {
            last = item.id;
            item.app = "Athren Recall".into();
            tx.execute(
                "UPDATE events SET app=?1,terms=?2 WHERE id=?3",
                params![item.app, search::index(&item), last],
            )?;
        }
    }
    tx.execute("UPDATE events SET source='recall' WHERE source=?", [old])?;
    tx.execute_batch("PRAGMA user_version=6;")?;
    tx.commit()?;
    Ok(())
}

// Keep app/time for past messaging visits. Strip older desktop titles, linked
// cues and search terms in the same transaction before readers can open the index.
fn reconcile_chat_visits(db: &Connection) -> Result<()> {
    let tx = db.unchecked_transaction()?;
    let mut affected = Vec::new();
    {
        let mut query = tx.prepare(
            "SELECT id,app,url,kind,source FROM events WHERE source='screen' OR url!=''",
        )?;
        let mut rows = query.query([])?;
        while let Some(row) = rows.next()? {
            let app: String = row.get(1)?;
            let desktop = row.get_ref(4)?.as_str()? == "screen" && privacy::chat_app(&app);
            let url = row.get_ref(2)?.as_str()?;
            if desktop
                || (!url.is_empty()
                    && url::Url::parse(url)
                        .ok()
                        .is_some_and(|link| link.host_str().is_some_and(privacy::chat_host)))
            {
                affected.push((
                    row.get::<_, i64>(0)?,
                    desktop && row.get_ref(3)?.as_str()? == "focus",
                ));
            }
        }
    }
    for (id, keep_visit) in affected {
        if !keep_visit {
            forget(&tx, id)?;
            continue;
        }
        let Some(mut item) = by_id(&tx, id)? else {
            continue;
        };
        if !privacy::prepare(&mut item, &Preferences::default()) {
            forget(&tx, id)?;
            continue;
        }
        // This one-time upgrade keeps only the app name of older chat visits.
        item.title.clone_from(&item.app);
        item.text.clear();
        item.url.clear();
        item.project.clear();
        tx.execute("DELETE FROM attached WHERE source=?1 OR prompt=?1", [id])?;
        tx.execute("DELETE FROM details WHERE id=?", [id])?;
        tx.execute(
            "UPDATE events SET title=app,text='',url='',project='',shared=0,terms=? WHERE id=?",
            params![search::index(&item), id],
        )?;
    }
    tx.execute_batch("PRAGMA user_version=5;")?;
    tx.commit()?;
    Ok(())
}

pub fn value(db: &Connection, k: &str) -> Result<Option<String>> {
    Ok(db
        .query_row("SELECT v FROM options WHERE k=?", [k], |r| r.get(0))
        .optional()?)
}
pub fn set(db: &Connection, k: &str, v: &str) -> Result<()> {
    db.execute(
        "INSERT INTO options(k,v) VALUES(?1,?2) ON CONFLICT(k) DO UPDATE SET v=excluded.v WHERE v!=excluded.v",
        [k, v],
    )?;
    Ok(())
}
pub fn profile(db: &Connection) -> Result<Option<crate::Profile>> {
    Ok(match value(db, "profile")? {
        Some(v) => Some(serde_json::from_str(&v)?),
        None => None,
    })
}
pub fn prefs(db: &Connection) -> Result<Preferences> {
    let (raw, watermark): (Option<String>, Option<String>) = db.prepare_cached(
        "SELECT (SELECT v FROM options WHERE k='preferences'),(SELECT v FROM options WHERE k='unverified_web_through')"
    )?.query_row([], |r| Ok((r.get(0)?, r.get(1)?)))?;
    let mut p: Preferences = raw
        .as_deref()
        .map(serde_json::from_str)
        .transpose()?
        .unwrap_or_default();
    // A read-only client can open the old store before the app upgrades it.
    p.unverified_web_through = watermark
        .and_then(|s| s.parse().ok())
        .filter(|n| *n >= 0)
        .unwrap_or(i64::MAX);
    Ok(p)
}

// A title-only visit may stay in Activity. Revoke its excerpt, derived search
// terms and any disclosure grant together, including for pinned pages.
fn revoke_visible_text(tx: &Connection) -> Result<()> {
    let mut ids = Vec::new();
    {
        let mut query = tx.prepare("SELECT id FROM events WHERE source='screen' AND text!=''")?;
        for row in query.query_map([], |row| row.get::<_, i64>(0))? {
            ids.push(row?);
        }
    }
    // A rebuild is cheaper for a large fraction of the index. Avoid a full
    // rewrite for a small change in a large, mostly imported history.
    let bulk = ids.len() >= 1024
        && !tx.query_row(
            "SELECT EXISTS(SELECT 1 FROM events LIMIT 1 OFFSET ?)",
            [ids.len() as i64 * 48],
            |r| r.get::<_, bool>(0),
        )?;
    let redact = || -> Result<()> {
        let mut get = tx.prepare(&format!("SELECT {COLUMNS} FROM events e WHERE id=?"))?;
        let mut unlink = tx.prepare("DELETE FROM attached WHERE source=?")?;
        let mut details = tx.prepare("DELETE FROM details WHERE id=?")?;
        let mut update = tx.prepare("UPDATE events SET text='', shared=0, terms=? WHERE id=?")?;
        for id in ids {
            let Some(mut item) = get.query_row([id], event).optional()? else {
                continue;
            };
            if !matches!(item.kind.as_str(), "mail" | "page" | "post" | "focus")
                && !privacy::private_chat(&item)
            {
                continue;
            }
            item.text.clear();
            unlink.execute([id])?;
            details.execute([id])?;
            update.execute(params![search::index(&item), id])?;
        }
        Ok(())
    };
    if bulk {
        rebuild_words(tx, redact)
    } else {
        redact()
    }
}

pub fn configure(db: &mut Connection, mut new: Preferences, now: i64) -> Result<Preferences> {
    if !matches!(new.days, 1 | 7 | 14 | 30 | 90 | 180 | 365) {
        return Err("Choose a supported retention period.".into());
    }
    for domain in &mut new.excluded_domains {
        *domain = domain.trim().trim_matches('.').to_ascii_lowercase();
        if domain.is_empty()
            || domain.len() > 253
            || !domain
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '.' || c == '-')
        {
            return Err("Enter a domain such as example.org, without a path.".into());
        }
    }
    new.excluded_apps.retain(|a| !a.trim().is_empty());
    let old = prefs(db)?;
    new.unverified_web_through = old.unverified_web_through;
    let tx = db.transaction()?;
    if !new.replies {
        tx.execute("DELETE FROM options WHERE k='reply_style'", [])?;
    }
    if old.daily_review && !new.daily_review {
        crate::evaluation::clear(&tx, now)?;
    } else if old.daily_review != new.daily_review || old.paused != new.paused {
        crate::evaluation::boundary(&tx, now)?;
    }
    if !new.learning
        || !new.assist
        || !new.activity
        || !new.agents
        || old.destinations != new.destinations
        || old.repositories != new.repositories
        || old.scope != new.scope
        || old.excluded_apps != new.excluded_apps
        || old.excluded_domains != new.excluded_domains
        || old.cross_project != new.cross_project
        || old.visible_text != new.visible_text
        || old.browser != new.browser
        || old.library != new.library
        || old.days != new.days
    {
        crate::ranking::reset(&tx)?;
    }
    if let Some(roots) = &new.repositories
        && old.repositories != new.repositories
    {
        if roots.len() > 32
            || roots
                .iter()
                .any(|r| !r.starts_with('/') || r.contains("/../") || r.len() > 4096 || r == "/")
        {
            return Err("Choose up to 32 individual Git folders.".into());
        }
        let encoded = serde_json::to_string(roots)?;
        tx.execute("DELETE FROM events WHERE source='library' AND id IN (
            SELECT d.id FROM details d JOIN events e ON d.id=e.id WHERE e.source='library'
            AND coalesce(json_extract(d.data,'$.root'),'') NOT IN (SELECT value FROM json_each(?)))",[encoded])?;
    }
    if !new.scope.is_empty()
        && (!new.scope.starts_with('/') || new.scope.contains("/../") || new.scope.len() > 4096)
    {
        return Err("Choose an absolute project folder.".into());
    }
    if old.scope != new.scope
        || old.cross_project != new.cross_project
        || old.everywhere != new.everywhere
    {
        // A grant belongs to the project selected when it was made.
        tx.execute("UPDATE events SET shared=0 WHERE shared=1", [])?;
    }
    if old.paused != new.paused {
        if new.paused {
            tx.execute("INSERT OR REPLACE INTO pauses VALUES(?,NULL)", [now])?;
        } else {
            tx.execute("UPDATE pauses SET stop=? WHERE stop IS NULL", [now])?;
        }
    }
    // A read started under an earlier grant can finish after access is restored.
    if old.visible_text != new.visible_text
        || old.paused != new.paused
        || old.activity != new.activity
        || old.excluded_apps != new.excluded_apps
        || old.excluded_domains != new.excluded_domains
    {
        set(&tx, "message_after", &now.to_string())?;
    }
    if !new.visible_text && old.visible_text {
        revoke_visible_text(&tx)?;
    }
    if !new.snippets && old.snippets {
        tx.execute(
            "DELETE FROM events WHERE source='screen' AND kind='selection'",
            [],
        )?;
    }
    if new.excluded_apps != old.excluded_apps
        || new.excluded_domains != old.excluded_domains
        || (!new.mail && old.mail)
    {
        // Keep excluded history out of the index, including pinned items and their linked references.
        let mut removed = Vec::new();
        {
            let mut query = tx.prepare(&format!("SELECT {COLUMNS} FROM events e"))?;
            for row in query.query_map([], event)? {
                let mut row = row?;
                let linked = [&row.title, &row.text, &row.project].iter().any(|field| {
                    privacy::links(field, &old).any(|s| privacy::clean_url(&s, &new).is_none())
                });
                if linked || !privacy::prepare(&mut row, &new) {
                    removed.push(row.id)
                }
            }
        }
        for id in removed {
            forget(&tx, id)?;
        }
    }
    if new.mail != old.mail
        || new.safari != old.safari
        || new.browser != old.browser
        || new.days > old.days
    {
        tx.execute("DELETE FROM options WHERE k LIKE 'cursor.browser.%'", [])?;
    }
    if new.days > old.days {
        tx.execute("DELETE FROM options WHERE k LIKE 'cursor.%'", [])?;
    }
    set(&tx, "preferences", &serde_json::to_string(&new)?)?;
    let clean = clean_time(&tx, now)?;
    if new.days < old.days {
        prune(&tx, clean, new.days)?;
    }
    // A date from before the shorter of the two choices says nothing any more: since then his days removed more.
    if new.days != old.days && kept_since(&tx, clean, new.days.min(old.days))?.is_none() {
        set(&tx, "trimmed", "0")?;
    }
    tx.commit()?;
    Ok(new)
}

// From when things count: after he cleared his history, and within his days. Cleared by a clock that was ahead, what comes
// from the files of agents and browsers waits for that date: nothing tells what he typed before he cleared from what came after.
pub fn start(db: &Connection, now: i64, p: &Preferences) -> Result<i64> {
    let floor = value(db, "cleared")?
        .and_then(|s| s.parse::<i64>().ok())
        .unwrap_or_default();
    Ok(floor.max(now - p.days * DAY))
}

// The same for what is on his screen now. That is new, also when the clock says it is before he cleared: otherwise nothing
// would be kept until that date. "add" takes a minute ago for now.
pub fn start_live(db: &Connection, now: i64, p: &Preferences) -> Result<i64> {
    let floor = start(db, now, p)?;
    Ok(if floor > now { now - 60_000 } else { floor })
}

// A read that was under way when he paused or changed what is read. Set by a clock that was ahead it holds nothing back.
fn before_change(db: &Connection, at: i64) -> Result<bool> {
    Ok(db
        .prepare_cached(
            "SELECT EXISTS(SELECT 1 FROM options WHERE k='message_after'
               AND CAST(v AS INTEGER) BETWEEN ?1 AND unixepoch()*1000+1000)",
        )?
        .query_row([at], |r| r.get(0))?)
}

// What Recall keeps goes by days. Only a store over this size loses its oldest screen items sooner, and never one of the
// newest 75,000. Settings says so once it has happened (`kept_since`). What a draft looks up grows with the store
// (`stress::full_store`): that is what this holds down, more than the disk. Common words took 117 ms at 75,000
// items (287 MB) and 730 ms at 2 GB, so twice as long at about 600 MB. 500 MB is 40 busy days of 3,250 items.
pub const STORE_LIMIT: i64 = 500_000_000;
const SCREEN_KEPT: i64 = 75_000;

// The time to clean up by. A clock set ahead makes every item look old, and what is removed does not come back. So this
// time moves on by what has really passed: the Mac's own counter, which nobody can set and which runs on in sleep. After a
// restart the counter begins again, and the clock is believed for up to two days. Where it is further ahead (it was set, or
// the Mac was off for long) nothing more is due until it has run evenly for a day.
struct CleanTime {
    good: i64,
    wall: i64,
    counter: i64,
    // How long the clock has been ahead and even, or -1.
    ahead: i64,
}
const SLACK: i64 = 600_000;

pub fn clean_time(db: &Connection, now: i64) -> Result<i64> {
    unsafe extern "C" {
        fn clock_gettime_nsec_np(clock: u32) -> u64;
    }
    // CLOCK_MONOTONIC_RAW in <time.h>.
    let counter = unsafe { clock_gettime_nsec_np(4) } / 1_000_000;
    clean_time_at(db, now, counter as i64)
}

pub fn clean_time_at(db: &Connection, now: i64, counter: i64) -> Result<i64> {
    let saved = value(db, "clean_time")?.and_then(|v| {
        let n: Vec<i64> = v.split(',').filter_map(|n| n.parse().ok()).collect();
        let [good, wall, counter, ahead] = n[..] else {
            return None;
        };
        Some(CleanTime {
            good,
            wall,
            counter,
            ahead,
        })
    });
    let fresh = saved.is_none();
    let last = match saved {
        Some(last) => last,
        // The first time: his newest item says when the clock was last right.
        None => {
            let newest: Option<i64> =
                db.query_row("SELECT max(at) FROM events WHERE at<=?", [now], |r| {
                    r.get(0)
                })?;
            let newest = newest.unwrap_or(now);
            CleanTime {
                good: newest,
                wall: newest,
                counter: i64::MAX,
                ahead: -1,
            }
        }
    };
    let shown = now - last.wall;
    let restarted = counter < last.counter;
    let passed = if !restarted {
        counter - last.counter
    } else if (0..=2 * DAY).contains(&shown) {
        shown
    } else {
        0
    };
    let mut next = CleanTime {
        good: now,
        wall: now,
        counter,
        ahead: -1,
    };
    if now > last.good + passed + SLACK {
        let even = last.ahead >= 0 && (restarted || (shown - passed).abs() <= SLACK);
        next.ahead = match (even, restarted) {
            (false, _) => 0,
            (true, true) => last.ahead + shown.clamp(0, DAY / 2),
            (true, false) => last.ahead + passed,
        };
        if next.ahead >= DAY {
            next.ahead = -1;
        } else {
            next.good = last.good + passed;
        }
    }
    let good = next.good;
    if fresh
        || restarted
        || (next.ahead < 0) != (last.ahead < 0)
        || next.ahead == 0
        || passed.max(shown.abs()) > 3_600_000
    {
        // On a full disk this cannot be kept. The next look then starts from the older one, which removes less.
        let _ = set(
            db,
            "clean_time",
            &format!("{good},{},{},{}", next.wall, next.counter, next.ahead),
        );
    }
    Ok(good)
}

// Removes what is past its days, all of it at once: for who picks a shorter period. A lot of it takes long.
pub fn prune(db: &Connection, now: i64, days: i64) -> Result<()> {
    // On a large expiry, FTS5 secure-delete otherwise decodes the same long
    // posting lists once per removed row. Probe only until a threshold is hit.
    let bulk = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM events WHERE at<? AND source!='library' AND pinned=0
                       AND NOT EXISTS (SELECT 1 FROM events c WHERE c.parent=events.id AND c.pinned=1)
                       LIMIT 1 OFFSET 16000)",
        [now - days * DAY],
        |r| r.get::<_, bool>(0),
    )?;
    if bulk {
        rebuild_words(db, || prune_rows(db, now, days))
    } else {
        prune_rows(db, now, days)
    }
}

// The bytes in use, not those of the file: that never shrinks, what is removed makes room in it.
pub fn used(db: &Connection) -> Result<i64> {
    let read = |name: &str| db.query_row(&format!("PRAGMA {name}"), [], |r| r.get::<_, i64>(0));
    // SQLCipher answers for the size of a page, in text.
    let size: String = db.query_row("PRAGMA cipher_page_size", [], |r| r.get(0))?;
    Ok((read("page_count")? - read("freelist_count")?) * size.parse::<i64>()?)
}

fn over(db: &Connection, limit: i64) -> Result<bool> {
    Ok(used(db)? > limit
        && db.query_row(
            "SELECT EXISTS(SELECT 1 FROM events WHERE source='screen' LIMIT 1 OFFSET ?)",
            [SCREEN_KEPT],
            |r| r.get(0),
        )?)
}

// Change the external content table and rebuild once, in the same transaction.
// Only the two FTS maintenance triggers are suspended. Foreign keys, permission
// invalidation and secure deletion remain active. A failed operation restores
// both triggers and the old index, even inside a larger settings transaction.
fn rebuild_words(db: &Connection, change: impl FnOnce() -> Result<()>) -> Result<()> {
    db.execute_batch("SAVEPOINT rebuild_words;")?;
    let result = (|| -> Result<()> {
        db.execute_batch("DROP TRIGGER del; DROP TRIGGER upd;")?;
        change()?;
        db.execute_batch("INSERT INTO words(words) VALUES('rebuild');")?;
        db.execute_batch(DELETE_TRIGGER)?;
        db.execute_batch(UPDATE_TRIGGER)?;
        db.execute_batch("RELEASE rebuild_words;")?;
        Ok(())
    })();
    if result.is_err() {
        db.execute_batch("ROLLBACK TO rebuild_words; RELEASE rebuild_words;")?;
    }
    result
}

// One short step of cleaning up, the oldest first: what is past its days, then what a store over its size has to spare. True
// when there may be more. A new visit waits for all of it, so TIME leaves room for what comes on top: finding what is due
// (5 ms at 500 MB), the commit (5) and, about every third time, the log that goes back into the file (16).
pub fn trim(db: &mut Connection, now: i64, days: i64, limit: i64) -> Result<bool> {
    const STEP: usize = 64;
    const TIME: Duration = Duration::from_millis(20);
    let tx = db.transaction()?;
    let (started, mut longest) = (Instant::now(), Duration::ZERO);
    let find = |sql: &str, from: i64| -> Result<Vec<(i64, i64)>> {
        Ok(tx
            .prepare_cached(&format!(
                "SELECT e.id,e.at FROM events e WHERE {sql} AND e.pinned=0
                   AND NOT EXISTS (SELECT 1 FROM events c WHERE c.parent=e.id AND c.pinned=1)
                 ORDER BY e.at,e.id LIMIT {STEP}"
            ))?
            .query_map([from], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<_>>()?)
    };
    let mut due = find("e.at<?1 AND e.source!='library'", now - days * DAY)?;
    let size = due.is_empty() && over(&tx, limit)?;
    if size {
        // In (time,id) order. Limit after skipping pins so old favorites and
        // their parents can't block the next batch.
        due = find(
            "e.source='screen' AND (e.at,e.id)<(SELECT at,id FROM events WHERE source='screen'
               ORDER BY at DESC,id DESC LIMIT 1 OFFSET ?1)",
            SCREEN_KEPT - 1,
        )?;
    }
    let mut gone = 0;
    for (id, at) in &due {
        // Not one more than fits, by the slowest so far.
        if gone > 0 && started.elapsed() + longest > TIME {
            break;
        }
        let begun = Instant::now();
        tx.prepare_cached("DELETE FROM events WHERE id=?")?
            .execute([id])?;
        // The search index is nearly all of the work, and holds it back until the next savepoint or the commit. Now, so that
        // it counts: a page takes 7 to 12 ms.
        tx.execute_batch("SAVEPOINT words; RELEASE words;")?;
        longest = longest.max(begun.elapsed());
        gone += 1;
        if size {
            set(&tx, "trimmed", &at.to_string())?;
        }
    }
    tx.commit()?;
    Ok(gone > 0 && (gone < due.len() || gone == STEP))
}

// From when his history is whole, if the size took something his days still promise: his oldest item, or that date itself. It
// passes by itself. Build 61, run in between, takes more without a word, so the date alone is not enough.
pub fn kept_since(db: &Connection, now: i64, days: i64) -> Result<Option<i64>> {
    Ok(db
        .query_row(
            "SELECT max(CAST(v AS INTEGER),(SELECT coalesce(min(at),0) FROM events WHERE source='screen' AND pinned=0))
             FROM options WHERE k='trimmed' AND CAST(v AS INTEGER)>?",
            [now - days * DAY],
            |r| r.get(0),
        )
        .optional()?)
}

fn prune_rows(db: &Connection, now: i64, days: i64) -> Result<()> {
    expire(db, now, days)?;
    db.execute("DELETE FROM events WHERE at<? AND source!='library' AND pinned=0 AND NOT EXISTS (SELECT 1 FROM events c WHERE c.parent=events.id AND c.pinned=1)",[now-days*DAY])?;
    Ok(())
}

// The small things beside the items: they never take long.
pub fn expire(db: &Connection, now: i64, days: i64) -> Result<()> {
    crate::evaluation::expire(db, now, days)?;
    crate::ranking::expire(db, now - days.clamp(1, 30) * DAY)?;
    db.execute(
        "DELETE FROM forgotten WHERE at<? AND identity NOT LIKE 'lib:%'",
        [now - 365 * DAY],
    )?;
    db.execute("DELETE FROM events WHERE pinned=0 AND id IN (SELECT id FROM events WHERE kind='clip' ORDER BY at DESC,id DESC LIMIT -1 OFFSET 80)",[])?;
    db.execute("DELETE FROM pauses WHERE stop<?", [now - 365 * DAY])?;
    Ok(())
}
pub fn clear(db: &mut Connection, now: i64) -> Result<()> {
    let tx = db.transaction()?;
    crate::evaluation::clear(&tx, now)?;
    crate::ranking::reset(&tx)?;
    set(&tx, "cleared", &now.to_string())?;
    set(&tx, "trimmed", "0")?;
    set(&tx, "dictionary", "1")?;
    rebuild_words(&tx, || {
        tx.execute_batch("INSERT OR REPLACE INTO forgotten SELECT identity,at FROM events WHERE source='library';
            DELETE FROM events;
            DELETE FROM forgotten WHERE identity NOT LIKE 'lib:%';
            DELETE FROM options WHERE k LIKE 'cursor.%' OR k='reply_style';")?;
        Ok(())
    })?;
    // About you facts came from the history being cleared; the user's own lines stay.
    if let Some(mut about) = profile(&tx)? {
        let facts: Vec<String> = about.facts.drain(..).map(|f| f.line).collect();
        let kept: Vec<&str> = about
            .text
            .lines()
            .filter(|l| !facts.iter().any(|f| f == l.trim()))
            .collect();
        about.text = kept.join("\n").trim().to_string();
        set(&tx, "profile", &serde_json::to_string(&about)?)?;
    }
    tx.commit()?;
    db.execute_batch("PRAGMA wal_checkpoint(TRUNCATE);")?;
    Ok(())
}

// An agent can mirror a draft after it was forgotten or compact a JSONL file,
// changing its byte offsets. Keep the original identity tombstones and a
// text-free match for the same short window used to coalesce duplicate turns.
fn replay_key(body: impl Hash, at: i64) -> String {
    let mut hash = DefaultHasher::new();
    body.hash(&mut hash);
    format!("mirror:{:016x}:{at:019}", hash.finish())
}
// A late callback receives a new database identity. Only suppress a
// forgotten observation at this exact time, never a later visit or reply.
fn chat_line_key(e: &Event, line: &str) -> String {
    // A thread is its address: the window's title can change between visits.
    let title = if thread(&e.url).is_some() {
        ""
    } else {
        &e.title
    };
    replay_key((&e.app, title, &e.url, line), 0).replacen("mirror:", "chatline:", 1)
}
// The address of one conversation, without what a site adds to it. Its messages carry their full date.
fn thread(url: &str) -> Option<&str> {
    let link = url.split(['?', '#']).next()?;
    let id = link.split("/messaging/thread/").nth(1)?.trim_matches('/');
    // "new" is a message he has not sent yet, to anyone.
    (!id.is_empty() && id != "new" && privacy::chat_page(link)).then_some(link)
}
fn passage_key(e: &Event) -> String {
    replay_key((&e.app, &e.title, &e.url, &e.text), e.at)
}
pub fn forgotten_prompt(db: &Connection, body: &str, from: i64, to: i64) -> Result<bool> {
    Ok(db
        .prepare_cached("SELECT EXISTS(SELECT 1 FROM forgotten WHERE identity BETWEEN ? AND ?)")?
        .query_row(params![replay_key(body, from), replay_key(body, to)], |r| {
            r.get(0)
        })?)
}
pub fn forget(db: &Connection, id: i64) -> Result<()> {
    crate::ranking::reset(db)?;
    // Chrome's own history still names the visit: the next import would bring its title back.
    if let Some(e) = by_id(db, id)?
        && e.source == "screen"
        && !e.url.is_empty()
    {
        db.execute(
            "INSERT OR REPLACE INTO forgotten VALUES(?,?)",
            params![replay_key(&e.url, e.at), e.at],
        )?;
    }
    remove_row(db, id)
}

// Pages the live reader has kept, by address. A browser's history names the same visits: without their words, and at the
// moment they were opened. The time here is when he last read there, up to an hour later (replace_visit).
pub struct Seen(HashMap<String, Vec<i64>>);
const BEFORE: i64 = 600_000;
const AFTER: i64 = 3_600_000;
impl Seen {
    pub fn since(db: &Connection, from: i64) -> Result<Self> {
        let mut pages = HashMap::<String, Vec<i64>>::new();
        let mut query = db.prepare(
            "SELECT url,at FROM events WHERE source='screen' AND at>=? AND url!='' AND kind IN ('page','post','mail')",
        )?;
        let mut rows = query.query([from.saturating_sub(BEFORE)])?;
        while let Some(r) = rows.next()? {
            pages.entry(r.get(0)?).or_default().push(r.get(1)?);
        }
        Ok(Self(pages))
    }
    // Or he has forgotten it since.
    pub fn has(&self, db: &Connection, url: &str, at: i64) -> Result<bool> {
        let (from, to) = (at - BEFORE, at + AFTER);
        Ok(self
            .0
            .get(url)
            .is_some_and(|kept| kept.iter().any(|t| (from..=to).contains(t)))
            || forgotten_prompt(db, url, from, to)?)
    }
}

// Changing links on a verified receipt replaces one local copy of the
// same prompt. An explicit Forget, including Undo, still clears all learning.
pub fn replace_receipt(db: &Connection, old: i64, current: i64) -> Result<()> {
    if old > 0
        && current > old
        && db.query_row(
            "SELECT EXISTS(SELECT 1 FROM events a JOIN events b ON b.id=?2 WHERE a.id=?1
         AND a.kind IN ('prompt','voice') AND a.source='recall' AND b.source=a.source
         AND a.kind=b.kind AND a.app=b.app AND a.text=b.text AND a.project=b.project
         AND a.pinned=0 AND a.rejected=0 AND a.shared=0)",
            params![old, current],
            |r| r.get::<_, bool>(0),
        )?
    {
        remove_row(db, old)?;
    }
    Ok(())
}

// A page read before its text had loaded, then read again within 2 s, is one visit: the watcher names the first record
// and the complete one replaces it. So does a longer read of the same page later in the visit. A read with other words
// (he opened a mail and scrolled) never takes the first one's place, nor does one from the next day: what he read before
// midnight stays on that day.
pub fn replace_visit(db: &Connection, old: i64, current: i64) -> Result<()> {
    if old <= 0 || current <= old {
        return Ok(());
    }
    let texts = db
        .query_row(
            "SELECT a.text,b.text,a.at,b.at FROM events a JOIN events b ON b.id=?2 WHERE a.id=?1
         AND a.source='screen' AND b.source='screen' AND a.app=b.app AND a.kind=b.kind
         AND a.kind IN ('page','post','focus','mail') AND (a.url!='' AND a.url=b.url OR a.url='' AND b.url='' AND a.title=b.title)
         AND b.at-a.at BETWEEN 0 AND 3600000 AND a.pinned=0 AND a.rejected=0 AND a.shared=0 AND a.uses=0",
            params![old, current],
            |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, i64>(2)?,
                    r.get::<_, i64>(3)?,
                ))
            },
        )
        .optional()?;
    let Some((before, after, from, to)) = texts else {
        return Ok(());
    };
    let day = |at| {
        Local
            .timestamp_millis_opt(at)
            .single()
            .map(|t| t.date_naive())
    };
    let replaced = if before.trim().is_empty() {
        to - from <= 2000
    } else {
        day(from) == day(to) && after.contains(before.trim_end_matches(" …"))
    };
    if replaced {
        remove_row(db, old)?;
    }
    Ok(())
}
fn remove_row(db: &Connection, id: i64) -> Result<()> {
    if let Some(e) = by_id(db, id)?
        && matches!(e.kind.as_str(), "prompt" | "voice" | "message")
    {
        let key = if e.kind == "message" {
            passage_key(&e)
        } else {
            replay_key(&e.text, e.at)
        };
        db.execute(
            "INSERT OR REPLACE INTO forgotten VALUES(?,?)",
            params![key, e.at],
        )?;
        // A forgotten chat line stays out of that chat's item while he keeps reading.
        if e.kind == "message" {
            for line in e.text.lines() {
                db.execute(
                    "INSERT OR REPLACE INTO forgotten VALUES(?,?)",
                    params![chat_line_key(&e, line), e.at],
                )?;
            }
        }
    }
    db.execute("INSERT OR REPLACE INTO forgotten SELECT a.identity,e.at FROM aliases a JOIN events e ON e.id=a.target WHERE e.id=?1 OR e.parent=?1",[id])?;
    // A forgotten dismissal still turns away the same agent proposal.
    db.execute(
        "INSERT OR REPLACE INTO forgotten SELECT 'dismissed:'||project||char(10)||lower(title),at FROM events
         WHERE id=?1 AND source='memory' AND rejected=1 AND identity GLOB 'agent:*'",
        [id],
    )?;
    db.execute(
        "INSERT OR REPLACE INTO forgotten SELECT identity,at FROM events WHERE id=?1 OR parent=?1",
        [id],
    )?;
    db.execute("DELETE FROM events WHERE id=?", [id])?;
    Ok(())
}
pub fn by_id(db: &Connection, id: i64) -> Result<Option<Event>> {
    Ok(db
        .query_row(
            &format!("SELECT {COLUMNS} FROM events e WHERE id=?"),
            [id],
            event,
        )
        .optional()?)
}

pub fn insert(
    db: &Connection,
    e: &Event,
    identity: &str,
    parent: Option<i64>,
) -> Result<Option<i64>> {
    let mut statement=db.prepare_cached("INSERT INTO events(at,kind,app,title,text,url,project,source,terms,identity,parent)
        SELECT ?1,?2,?3,?4,?5,?6,?7,?8,?9,?10,?11 WHERE NOT EXISTS(SELECT 1 FROM forgotten WHERE identity=?10)
        AND NOT EXISTS(SELECT 1 FROM pauses WHERE start<=?1 AND (stop IS NULL OR stop>=?1))
        ON CONFLICT(identity) DO NOTHING")?;
    let n = statement.execute(params![
        e.at,
        e.kind,
        e.app,
        e.title,
        e.text,
        e.url,
        e.project,
        e.source,
        search::index(e),
        identity,
        parent
    ])?;
    Ok((n == 1).then(|| db.last_insert_rowid()))
}

pub fn record(db: &Connection, p: &Preferences, mut e: Event, key: &str) -> Result<Option<i64>> {
    if p.paused || !privacy::prepare(&mut e, p) {
        return Ok(None);
    }
    if e.kind == "message" {
        // The watcher already removes overlap. Two identical replies in one
        // viewport can share every visible field, including the observation time.
        let stale = db
            .prepare_cached("SELECT EXISTS(SELECT 1 FROM forgotten WHERE identity=?)")?
            .query_row([passage_key(&e)], |r| r.get::<_, bool>(0))?;
        if stale || before_change(db, e.at)? {
            return Ok(None);
        }
    } else if e.source == "screen" {
        // The watcher coalesces repeated focus notifications within a visit.
        // A return via an excluded app can occur without an intervening record.
        let span = match e.kind.as_str() {
            "focus" | "post" | "page" | "mail" => 1,
            "click" => 260,
            _ => 45_000,
        };
        let same=db.query_row("SELECT 1 FROM events WHERE at>?1 AND at<=?7 AND source='screen' AND app=?2 AND kind=?3 AND title=?4 AND url=?5 AND text=?6 LIMIT 1",
              params![e.at-span,e.app,e.kind,e.title,e.url,e.text,e.at], |_|Ok(true)).optional()?.unwrap_or(false);
        if same {
            return Ok(None);
        }
    }
    let id = insert(db, &e, key, None)?;
    if let Some(id) = id
        && matches!(e.kind.as_str(), "prompt" | "voice" | "note")
    {
        index_links(db, p, &e, key, id)?;
    }
    if let Some(id) = id
        && p.learning
        && matches!(e.kind.as_str(), "prompt" | "voice")
    {
        crate::collection::learn(db, &e, id, key)?;
    }
    Ok(id)
}

// A chat keeps one item while he reads it: lines seen again are not added
// twice, lines above or below join in order. A later visit, or an item that
// would pass the text limit, starts a new one.
const CHAT_SPAN: i64 = 6 * 3_600_000;
pub fn conversation(
    db: &Connection,
    p: &Preferences,
    view: &Event,
    rows: &[String],
    partial: bool,
    stamp: i64,
) -> Result<Option<Event>> {
    let mut lines = Vec::new();
    let mut e = Event {
        at: view.at,
        kind: "message".into(),
        app: view.app.clone(),
        title: view.title.clone(),
        url: view.url.clone(),
        source: "screen".into(),
        ..Event::default()
    };
    if !privacy::prepare(&mut e, p) {
        return Ok(None);
    }
    // A thread goes on across visits. Elsewhere a line says only "14:50", which tomorrow is another message.
    let link = thread(&e.url).map(str::to_owned);
    let from = if link.is_some() {
        i64::MIN
    } else {
        e.at - CHAT_SPAN
    };
    e.url = link.unwrap_or(e.url);
    if e.title.is_empty() && from != i64::MIN {
        e.title = "LinkedIn".into();
    }
    let mut forgotten =
        db.prepare_cached("SELECT EXISTS(SELECT 1 FROM forgotten WHERE identity=? AND at>=?)")?;
    for row in rows {
        let mut line = e.clone();
        line.text = row.split_whitespace().collect::<Vec<_>>().join(" ");
        if !privacy::prepare(&mut line, p) {
            return Ok(None);
        }
        if !line.text.is_empty()
            && !forgotten.query_row(params![chat_line_key(&e, &line.text), from], |r| {
                r.get::<_, bool>(0)
            })?
        {
            lines.push(line.text);
        }
    }
    if lines.is_empty() {
        return Ok(None);
    }
    if before_change(db, e.at)? {
        return Ok(None);
    }
    // A thread is found by its address alone (the index `threads`), any other chat among those of the last hours.
    let known = if from == i64::MIN { "url!='' AND" } else { "" };
    let recent: Vec<(i64, String, String, String)> = db
        .prepare_cached(&format!(
            "SELECT id,text,title,identity FROM events WHERE {known} identity GLOB 'chat:*' AND source='screen' AND kind='message'
             AND app=?1 AND (title=?2 OR ?6) AND url=?3 AND at>=?4 AND at<=?5 ORDER BY at DESC LIMIT 6"
        ))?
        .query_map(
            params![e.app, e.title, e.url, from, e.at, from == i64::MIN],
            |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
        )?
        .collect::<rusqlite::Result<_>>()?;
    // A read that did not reach the heading does not rename the conversation.
    if e.title.is_empty() {
        e.title = recent
            .first()
            .map_or_else(|| "LinkedIn".into(), |(_, _, title, _)| title.clone());
    }
    let now = Local
        .timestamp_millis_opt(e.at)
        .single()
        .unwrap_or_else(Local::now)
        .naive_local();
    let mut id = None;
    for (n, (old, text, _, identity)) in recent.iter().enumerate() {
        let before: Vec<String> = text.lines().map(str::to_owned).collect();
        let merged = merge_lines(&before, &lines, now);
        // Nothing new, also when he scrolls back into an item that is full.
        if merged == before {
            return Ok(None);
        }
        // An item goes on as long as its first words may be kept: its own time moves with every message.
        let first = identity.split(':').nth(1).and_then(|at| at.parse().ok());
        let expired = first.is_none_or(|first: i64| e.at - first > p.days * DAY);
        if n > 0 || expired || merged.join("\n").chars().count() > 8192 {
            continue;
        }
        // A message read between two others was missing there: the gap is closed.
        let whole = |w: &[String]| w.iter().zip(&before).all(|(a, b)| same_line(a, b));
        let closed = !partial && !merged.windows(before.len().max(1)).any(whole);
        id = Some((*old, merged, closed));
    }
    let id = if let Some((old, merged, closed)) = id {
        if closed {
            db.execute("DELETE FROM details WHERE id=?", [old])?;
        }
        e.text = merged.join("\n");
        db.execute(
            "UPDATE events SET at=?,title=?,text=?,terms=? WHERE id=?",
            params![e.at, e.title, e.text, search::index(&e), old],
        )?;
        Some(old)
    } else {
        // More than an item holds: the oldest messages give way, never the newest.
        while lines.len() > 1 && lines.join("\n").chars().count() > 8192 {
            lines.remove(0);
        }
        e.text = lines.join("\n");
        record(db, p, e, &format!("chat:{}:{stamp}", view.at))?
    };
    let Some(id) = id else { return Ok(None) };
    if partial {
        db.execute(
            "INSERT OR REPLACE INTO details(id,data) VALUES(?, '{\"partial\":true}')",
            [id],
        )?;
    }
    by_id(db, id)
}

// When a chat line was sent: "sam 14:50: …" and "sam 2:50 PM: …" (the last day that had that time), "sam Thursday at
// 14:50: …", "sam 21 December at 14:50: …", with or without a year. `now`: when it was on screen.
fn clock(line: &str, now: NaiveDateTime) -> Option<NaiveDateTime> {
    let mut words = line.split(": ").next()?.rsplit(' ').peekable();
    let half = words
        .next_if(|w| w.eq_ignore_ascii_case("am") || w.eq_ignore_ascii_case("pm"))
        .map(|w| w.eq_ignore_ascii_case("pm"));
    let (h, m) = words.next()?.split_once([':', '.'])?;
    let (h, m) = (h.parse::<u32>().ok()?, m.parse::<u32>().ok()?);
    let hour = half.map_or(h, |pm| h % 12 + if pm { 12 } else { 0 });
    let time = NaiveTime::from_hms_opt(hour, m, 0)?;
    let today = now.date();
    if words
        .next_if(|w| ["at", "om", "um"].contains(&w.to_lowercase().as_str()))
        .is_none()
    {
        // Read just after midnight, "23:50" was yesterday.
        let ahead = today.and_time(time) > now + TimeDelta::minutes(5);
        return Some((today - TimeDelta::days(i64::from(ahead))).and_time(time));
    }
    let word = |w: Option<&str>| {
        w.unwrap_or_default()
            .trim_end_matches(['.', ','])
            .to_lowercase()
    };
    let mut last = word(words.next());
    let year = last
        .parse::<i32>()
        .ok()
        .filter(|y| (2000..2200).contains(y));
    if year.is_some() {
        last = word(words.next());
    }
    let days = [
        "monday maandag montag",
        "tuesday dinsdag dienstag",
        "wednesday woensdag mittwoch",
        "thursday donderdag donnerstag",
        "friday vrijdag freitag",
        "saturday zaterdag samstag",
        "sunday zondag sonntag",
    ];
    let months = [
        "jan",
        "feb",
        "mar maa mär",
        "apr",
        "may mei mai",
        "jun",
        "jul",
        "aug",
        "sep",
        "oct okt",
        "nov",
        "dec dez",
    ];
    let date = if ["yesterday", "gisteren", "gestern"].contains(&last.as_str()) {
        Some(today - TimeDelta::days(1))
    } else if let Some(day) = days.iter().position(|d| d.split(' ').any(|d| d == last)) {
        let back =
            (i64::from(today.weekday().num_days_from_monday()) - day as i64 - 1).rem_euclid(7) + 1;
        Some(today - TimeDelta::days(back))
    } else {
        let short: String = last.chars().take(3).collect();
        let month = months.iter().position(|m| m.split(' ').any(|m| m == short));
        let day = word(words.next()).parse::<u32>().ok();
        month.zip(day).and_then(|(month, day)| {
            let on = |year| NaiveDate::from_ymd_opt(year, month as u32 + 1, day);
            match year {
                Some(year) => on(year),
                // Without a year it is the last one that was not after today.
                None => (0..5).find_map(|n| on(today.year() - n).filter(|d| *d <= today)),
            }
        })
    };
    // A date in words this does not know is still earlier than today.
    Some(date.unwrap_or(NaiveDate::MIN).and_time(time))
}

// The same message in two views. A voice message names no sender: "Someone" until the view shows whose chat it is.
fn same_line(a: &str, b: &str) -> bool {
    let unnamed = |a: &str, b: &str| {
        a.strip_prefix("Someone ")
            .and_then(|rest| b.strip_suffix(rest))
            .is_some_and(|who| {
                who.ends_with(' ')
                    && who != "Me "
                    && !who.contains(": ")
                    && !who.ends_with(" at ")
                    && !who.ends_with(" om ")
            })
    };
    a == b || unnamed(a, b) || unnamed(b, a)
}

// Lay the visible lines over the stored ones by the lines they share, in order. Lines only one side has go between
// their neighbours by time: a view can miss a row that sat under a menu, and a row can come and go. Without an
// overlap, a view that starts earlier than the item goes above it.
pub(crate) fn merge_lines(old: &[String], new: &[String], now: NaiveDateTime) -> Vec<String> {
    let (o, n) = (old.len(), new.len());
    let sent = |l: &[String]| l.iter().map(|l| clock(l, now)).collect::<Vec<_>>();
    let (old_at, new_at) = (sent(old), sent(new));
    // The longest common run in order; a line with who and when counts far more than a notice.
    let mut best = vec![0u32; (o + 1) * (n + 1)];
    let at = |i: usize, j: usize| i * (n + 1) + j;
    for i in (0..o).rev() {
        for j in (0..n).rev() {
            let same = if same_line(&old[i], &new[j]) {
                best[at(i + 1, j + 1)] + if new_at[j].is_some() { 100 } else { 1 }
            } else {
                0
            };
            best[at(i, j)] = same.max(best[at(i + 1, j)]).max(best[at(i, j + 1)]);
        }
    }
    let mut shared = Vec::new();
    let (mut i, mut j) = (0, 0);
    while i < o && j < n {
        let here = best[at(i, j)];
        if same_line(&old[i], &new[j])
            && here == best[at(i + 1, j + 1)] + if new_at[j].is_some() { 100 } else { 1 }
        {
            shared.push((i, j));
            (i, j) = (i + 1, j + 1);
        } else if here == best[at(i + 1, j)] {
            i += 1;
        } else {
            j += 1;
        }
    }
    // One short line can recur elsewhere in a chat. Alone it only joins the two at an end of the item.
    let clocked: Vec<_> = shared
        .iter()
        .filter(|(_, j)| new_at[*j].is_some())
        .collect();
    let joins = match clocked[..] {
        [] => false,
        [(i, _)] => {
            new_at.iter().flatten().count() <= 2
                || !old_at[..*i].iter().any(Option::is_some)
                || !old_at[i + 1..].iter().any(Option::is_some)
        }
        _ => true,
    };
    if !joins {
        let (last, first) = (
            new_at.iter().flatten().last(),
            old_at.iter().flatten().next(),
        );
        return match (last, first) {
            (Some(a), Some(b)) if a < b => [new, old].concat(),
            _ => [old, new].concat(),
        };
    }
    let mut out = Vec::with_capacity(o + n);
    let (mut i, mut j) = (0, 0);
    for (next_i, next_j) in shared.into_iter().chain([(o, n)]) {
        while i < next_i || j < next_j {
            let earlier =
                matches!((old_at.get(i), new_at.get(j)), (Some(Some(a)), Some(Some(b))) if b < a);
            if j < next_j && (i == next_i || earlier) {
                out.push(new[j].clone());
                j += 1;
            } else {
                out.push(old[i].clone());
                i += 1;
            }
        }
        if next_i < o {
            let known = if old[next_i].starts_with("Someone ") {
                &new[next_j]
            } else {
                &old[next_i]
            };
            out.push(known.clone());
            (i, j) = (next_i + 1, next_j + 1);
        }
    }
    out
}

pub fn index_links(db: &Connection, p: &Preferences, e: &Event, key: &str, id: i64) -> Result<()> {
    // A post embedded in a long prompt must be retrievable as a post even after the tab is closed.
    let mut seen = std::collections::HashSet::new();
    for (i, url) in privacy::links(&e.text, p).take(16).enumerate() {
        if !seen.insert(url.clone()) {
            continue;
        }
        let u = url::Url::parse(&url)?;
        let h = u.host_str().unwrap_or_default();
        if privacy::mail_host(h) || privacy::chat_host(h) {
            continue;
        }
        let post = privacy::social(h) && u.path().contains("/status/");
        let label = if post {
            format!("@{} on X", u.path().split('/').nth(1).unwrap_or_default())
        } else {
            h.to_string()
        };
        let (before, _) = e.text.split_once(&url).unwrap_or_default();
        let nearby = before
            .chars()
            .rev()
            .take(180)
            .collect::<String>()
            .chars()
            .rev()
            .collect::<String>();
        let child = Event {
            at: e.at,
            app: e.app.clone(),
            kind: if post { "post" } else { "page" }.into(),
            title: label,
            text: nearby
                .split("http")
                .next()
                .unwrap_or_default()
                .trim()
                .to_owned(),
            url,
            project: e.project.clone(),
            source: e.source.clone(),
            ..Event::default()
        };
        insert(db, &child, &format!("{key}:url:{i}"), Some(id))?;
    }
    Ok(())
}

pub fn list(
    db: &Connection,
    q: &str,
    filter: &str,
    before: (i64, i64),
    now: i64,
    limit: i64,
) -> Result<Vec<Event>> {
    let mut items = list_since(db, q, (filter, "", false), (0, 0), before, now, limit)?;
    if filter == "dictionary" {
        let p = prefs(db)?;
        items.retain(|e| !p.paused && p.learning && crate::collection::parent_enabled(db, e, &p));
    }
    Ok(items)
}

pub fn projects(db: &Connection) -> Result<Vec<String>> {
    let mut statement = db.prepare("SELECT DISTINCT project FROM events WHERE source='library' AND parent IS NULL AND rejected=0 AND project<>'' ORDER BY project COLLATE NOCASE LIMIT 100")?;
    Ok(statement
        .query_map([], |row| row.get::<_, String>(0))?
        .collect::<rusqlite::Result<_>>()?)
}

pub(super) fn history_query(
    db: &Connection,
    q: &str,
    filter: &str,
    pinned: bool,
    before: i64,
    now: i64,
) -> Result<(String, String)> {
    history_query_words(db, q, filter, pinned, before, now, false)
}

// `exact`: each term matches a whole word ("rob", never "robotics").
fn history_query_words(
    db: &Connection,
    q: &str,
    filter: &str,
    pinned: bool,
    before: i64,
    now: i64,
    exact: bool,
) -> Result<(String, String)> {
    let extra = match filter {
        "search" => "AND e.kind NOT IN ('rejection','correction')",
        "all" => "AND e.source NOT IN ('library','memory')",
        "library" => "",
        "patterns" => "AND e.source='library'",
        "favorites" => "AND e.pinned=1",
        "interfaces" => {
            "AND e.source='library' AND e.kind IN ('component','interaction','library')"
        }
        "motion" => "AND e.kind IN ('motion','clip')",
        "features" => "AND e.kind='feature'",
        "backend" => "AND e.kind IN ('backend','template')",
        "inspiration" => {
            "AND (e.kind IN ('post','note','page') OR e.kind='clip' AND e.url!='') IS TRUE"
        }
        "observed" => "AND e.source='memory' AND e.pinned=0",
        "endorsed" => "AND e.source='memory' AND e.pinned=1",
        "memories" => "AND e.source='memory'",
        "profile" => "AND e.source='memory' AND e.kind!='correction'",
        // The editor includes disabled rules. The speech engine requests only enabled ones.
        "spellings" => "AND e.source='memory' AND e.kind='correction'",
        "dictionary" => "AND e.kind='correction' AND e.pinned=1",
        "rejected" => "AND e.rejected=1 AND e.kind NOT IN ('redraw','revision')
            AND (e.source!='library' OR NOT EXISTS (SELECT 1 FROM details d WHERE d.id=e.id AND json_extract(d.data,'$.unavailable')=1))",
        "shared" => "AND e.shared=1",
        "web" => "AND e.kind IN ('page','post')",
        "mail" => "AND e.kind='mail'",
        "prompts" => "AND e.kind IN ('prompt','voice')",
        "activity" => "AND e.source='screen' AND e.kind NOT IN ('page','post')",
        "screenshots" => "AND e.source='screen' AND e.kind IN ('page','post','focus')",
        "saved" => "AND e.pinned=1",
        "voice" => "AND e.kind='voice'",
        "codex" => "AND e.app='Codex'",
        "claude" => "AND e.app='Claude Code'",
        "today" => {
            "AND date(e.at/1000,'unixepoch','localtime')=date(?4/1000,'unixepoch','localtime')"
        }
        _ => return Err("Unknown history filter.".into()),
    };
    let allowed = if filter == "rejected" {
        ""
    } else {
        "AND e.rejected=0 AND e.kind NOT IN ('redraw','revision')"
    };
    // Give SQLite one upper bound so a deep page seeks straight to its cursor.
    let upper = if before == 0 || before > now.saturating_add(5000) {
        "e.at<=?4+5000"
    } else {
        "(e.at,e.id)<(?1,?2)"
    };
    let star = if exact { "" } else { "*" };
    let mut pattern = search::terms(q, false)
        .iter()
        .map(|t| format!("\"{t}\"{star}"))
        .collect::<Vec<_>>()
        .join(" AND ");
    let hits = if pattern.is_empty() && !q.trim().is_empty() {
        // Unicode61 omits symbols. A literal emoji query must not show
        // every visit as if the search box were empty.
        pattern = q.trim().to_owned();
        "AND (instr(title, ?3) OR instr(text, ?3))"
    } else if pattern.is_empty() {
        ""
    } else if filter == "screenshots" {
        "AND EXISTS(SELECT 1 FROM words WHERE rowid=e.id AND words MATCH ?3)"
    } else if db.query_row(
        "SELECT EXISTS(SELECT 1 FROM words WHERE words MATCH ? LIMIT 1 OFFSET 300)",
        [&pattern],
        |r| r.get::<_, bool>(0),
    )? {
        // More than a page of hits: walk the ordered index and stop at LIMIT.
        "AND (id IN (SELECT rowid FROM words WHERE words MATCH ?3)) IS TRUE"
    } else {
        // Sparse hits can look up their rows directly, even deep in history.
        "AND id IN (SELECT rowid FROM words WHERE words MATCH ?3)"
    };
    // Choose a matching visit across all pages, independent of the scroll cursor.
    let distinct = if matches!(filter, "library" | "inspiration" | "favorites") {
        let visits = format!(
            "FROM events WHERE rejected=0 AND {VISIT} AND at<=?4+5000 AND (?6=0 OR at>=?6) AND (?7='' OR project=?7)"
        );
        let winner = if pattern.is_empty() {
            format!(
                "e.id=(SELECT id {visits} AND url=e.url ORDER BY pinned DESC,at DESC,id DESC LIMIT 1)"
            )
        } else {
            // Rank hits once. Repeating a URL lookup for each hit can rescan
            // thousands of newer, non-matching visits to the same page.
            format!("e.id IN (SELECT id FROM (
                SELECT id,row_number() OVER (PARTITION BY url ORDER BY pinned DESC,at DESC,id DESC) AS priority
                {visits} {hits}) WHERE priority=1)")
        };
        // A clip illustrates its saved page in Web. Keep standalone clips
        // and clip-only search hits discoverable, and preserve Motion history.
        let cover = if filter == "inspiration" && pattern.is_empty() {
            format!(
                "AND (e.kind!='clip' OR NOT EXISTS (
                SELECT 1 {visits} AND url=e.url AND project=e.project))"
            )
        } else {
            String::new()
        };
        format!("AND {GALLERY} AND (e.kind NOT IN ('post','page') OR {winner}) {cover}")
    } else {
        String::new()
    };
    let pin = if pinned { "AND e.pinned=1" } else { "" };
    // Screenshots use the cache's IDs as their scope instead of a Library
    // project. Seek by row ID, even for a sparse match deep in the timeline.
    let scope = if filter == "screenshots" {
        "e.id IN (SELECT value FROM json_each(nullif(?7,'')) WHERE type='integer')"
    } else {
        "(?7='' OR e.project=?7)"
    };
    // With ANALYZE and bound dates SQLite can prefer a full scan and sort
    // over a 48-row seek. Keep the ordinary Activity cursor on the timeline.
    let order = if filter == "all" && !pinned && pattern.is_empty() {
        "INDEXED BY timeline"
    } else if filter == "screenshots" {
        "NOT INDEXED"
    } else {
        ""
    };
    Ok((format!(
        "FROM events e {order} WHERE {upper} AND (e.at,e.id)>=(?6,?8) AND {scope} {hits} {extra} {allowed} {pin} {distinct}
         ORDER BY e.at DESC,e.id DESC LIMIT ?5"
    ), pattern))
}

// Only the final visible session can cross the page boundary. Count that
// continuation against the same cursor and filters, without reading its text.
pub fn session_tail(
    db: &Connection,
    q: &str,
    (filter, pinned): (&str, bool),
    after: (i64, i64),
    before: (i64, i64),
    now: i64,
) -> Result<i64> {
    if !matches!(filter, "all" | "web" | "activity" | "prompts") || before.0 <= 0 {
        return Err("A session needs an Activity filter and a visit cursor.".into());
    }
    let (sql, pattern) = history_query(db, q, filter, pinned, before.0, now)?;
    let lower = after.max((before.0.saturating_sub(20 * 60_000), 0));
    let mut statement = db.prepare(&format!("SELECT e.at,e.kind IN ('prompt','voice') {sql}"))?;
    let mut rows = statement.query(params![
        before.0, before.1, pattern, now, -1, lower.0, "", lower.1
    ])?;
    let mut last = before.0;
    let mut count = 0;
    while let Some(row) = rows.next()? {
        let at: i64 = row.get(0)?;
        if row.get::<_, bool>(1)? || last.saturating_sub(at) > 8 * 60_000 {
            break;
        }
        count += 1;
        last = at;
    }
    Ok(count)
}

pub fn list_since(
    db: &Connection,
    q: &str,
    (filter, scope, pinned): (&str, &str, bool),
    after: (i64, i64),
    before: (i64, i64),
    now: i64,
    limit: i64,
) -> Result<Vec<Event>> {
    list_rows(
        db,
        q,
        (filter, scope, pinned),
        after,
        before,
        now,
        limit,
        false,
    )
}

// The resolver's check of what a draft names: whole words, and only what search itself may return under his
// settings (Activity, browser, mail, Safari, retention, pause), never a library item. "cach*" also finds "cache" and "caching".
pub fn list_words(
    db: &Connection,
    q: &str,
    filter: &str,
    now: i64,
    limit: i64,
) -> Result<Vec<Event>> {
    let prefs = prefs(db)?;
    let (q, exact) = q.strip_suffix('*').map_or((q, true), |stem| (stem, false));
    Ok(list_rows(
        db,
        q,
        (filter, "", false),
        (0, 0),
        (0, 0),
        now,
        limit,
        exact,
    )?
    .into_iter()
    .filter(|e| e.source != "library" && crate::collection::eligible(db, e, &prefs, now))
    .collect())
}

#[allow(clippy::too_many_arguments)]
fn list_rows(
    db: &Connection,
    q: &str,
    (filter, scope, pinned): (&str, &str, bool),
    after: (i64, i64),
    before: (i64, i64),
    now: i64,
    limit: i64,
    exact: bool,
) -> Result<Vec<Event>> {
    let (sql, pattern) = history_query_words(db, q, filter, pinned, before.0, now, exact)?;
    let mut stmt = db.prepare(&format!("SELECT {COLUMNS} {sql}"))?;
    Ok(stmt
        .query_map(
            params![
                before.0,
                before.1,
                pattern,
                now,
                limit.clamp(1, 300),
                after.0,
                scope,
                after.1
            ],
            event,
        )?
        .collect::<rusqlite::Result<_>>()?)
}

// Every Activity row from `after` up to `before`, newest first, without a page limit: a busy week is tens of thousands.
pub fn each(
    db: &Connection,
    after: i64,
    before: i64,
    now: i64,
    mut row: impl FnMut(Event),
) -> Result<()> {
    let (sql, _) = history_query(db, "", "all", false, before, now)?;
    let mut statement = db.prepare(&format!("SELECT {COLUMNS} {sql}"))?;
    let mut rows = statement.query(params![before, 0, "", now, -1, after, "", 0])?;
    while let Some(next) = rows.next()? {
        row(event(next)?);
    }
    Ok(())
}

// Resolve the interval before applying a child filter. Otherwise hiding
// prompts can merge the Web visits from two different tasks. Only session
// heads need a label, so never deserialize full events on this scan.
#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct WorkPeriod {
    pub first_at: i64,
    pub first_id: i64,
    pub last_at: i64,
    pub last_id: i64,
    pub count: usize,
    pub name: String,
    pub project: String,
    pub kind: String,
    pub app: String,
    pub origin: String,
}

pub fn work_sessions(
    db: &Connection,
    after: i64,
    before: (i64, i64),
    now: i64,
    limit: i64,
) -> Result<Vec<WorkPeriod>> {
    use chrono::Timelike;
    let (sql, _) = history_query(db, "", "all", false, before.0, now)?;
    let mut statement = db.prepare(&format!(
        "SELECT e.at,e.id,e.kind IN ('prompt','voice') {sql}"
    ))?;
    let mut rows = statement.query(params![before.0, before.1, "", now, -1, after, "", 0])?;
    let mut title = db.prepare(
        "SELECT substr(CASE
        WHEN kind IN ('mail','message','selection') THEN app
        WHEN kind IN ('prompt','voice','click','point') AND text!='' THEN text
        WHEN title!='' THEN title WHEN project!='' THEN project ELSE app END,1,140),
        kind,app,CASE WHEN kind IN ('page','post') THEN url ELSE '' END,
        CASE WHEN kind IN ('mail','message','selection') THEN '' ELSE substr(project,1,64) END
        FROM events WHERE id=?",
    )?;
    let mut periods: Vec<WorkPeriod> = Vec::new();
    let mut midnight = i64::MAX;
    let limit = limit.clamp(1, 32) as usize;
    while let Some(row) = rows.next()? {
        let at: i64 = row.get(0)?;
        let id = row.get(1)?;
        if let Some(current) = periods.last_mut()
            && !row.get::<_, bool>(2)?
            && at >= midnight
            && current.first_at.saturating_sub(at) <= 8 * 60_000
            && current.last_at.saturating_sub(at) <= 20 * 60_000
        {
            current.first_at = at;
            current.first_id = id;
            current.count += 1;
            continue;
        }
        if periods.len() == limit {
            break;
        }
        if at < midnight {
            let time = Local
                .timestamp_millis_opt(at)
                .single()
                .ok_or("Invalid activity date")?;
            midnight = time
                .date_naive()
                .and_hms_opt(0, 0, 0)
                .and_then(|d| d.and_local_timezone(Local).earliest())
                .map(|t| t.timestamp_millis())
                .unwrap_or_else(|| at - time.num_seconds_from_midnight() as i64 * 1000);
        }
        let (name, kind, app, url, project): (String, String, String, String, String) = title
            .query_row([id], |r| {
                Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?))
            })?;
        let origin = url::Url::parse(&url)
            .ok()
            .filter(|s| matches!(s.scheme(), "https" | "http"))
            .map(|s| s.origin().ascii_serialization())
            .unwrap_or_default();
        periods.push(WorkPeriod {
            first_at: at,
            first_id: id,
            last_at: at,
            last_id: id,
            count: 1,
            app,
            kind,
            origin,
            project,
            name: name.split_whitespace().collect::<Vec<_>>().join(" "),
        });
    }
    Ok(periods)
}
