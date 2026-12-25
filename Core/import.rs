use crate::{Event, Preferences, Result, num, privacy, search, store, text};
use chrono::DateTime;
use rusqlite::{Connection, OpenFlags, OptionalExtension, params};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::path::Path;
use std::time::Duration;

pub(crate) fn readonly(file: &Path) -> Result<Connection> {
    let c = Connection::open_with_flags(
        file,
        OpenFlags::SQLITE_OPEN_READ_ONLY | OpenFlags::SQLITE_OPEN_NO_MUTEX,
    )?;
    c.busy_timeout(Duration::from_millis(150))?;
    c.execute_batch("PRAGMA query_only=ON;PRAGMA trusted_schema=OFF;PRAGMA temp_store=MEMORY;PRAGMA cache_size=-512;")?;
    Ok(c)
}
pub(crate) fn project(s: &str) -> String {
    Path::new(s)
        .file_name()
        .and_then(|n| n.to_str())
        .unwrap_or_default()
        .into()
}
pub(crate) fn millis(s: &str) -> i64 {
    DateTime::parse_from_rfc3339(s).map_or(0, |t| t.timestamp_millis())
}
pub(crate) fn useful(s: &str) -> bool {
    !s.trim().is_empty()
        && ![
            "<environment_context>",
            "# AGENTS.md instructions",
            "<instructions>",
            "<command-name>",
            "<local-command",
            "<system-reminder>",
            "<task-notification>",
            "<turn_aborted>",
            "<subagent_notification>",
            "<codex_delegation>",
            "You are a code reviewer",
        ]
        .iter()
        .any(|a| s.trim_start().starts_with(a))
}

fn outcome(status: &str, replied: bool, duration_ms: Option<i64>) -> String {
    let label = match status {
        "completed" if replied => "Reply received",
        "completed" => "Turn ended",
        "interrupted" => "Interrupted",
        "failed" => "Failed",
        _ => return "Codex prompt".into(),
    };
    let Some(ms) = duration_ms.filter(|ms| *ms >= 0) else {
        return label.into();
    };
    let seconds = ms.saturating_add(500) / 1000;
    let (h, m, s) = (seconds / 3600, seconds / 60 % 60, seconds % 60);
    if h > 0 {
        format!("{label} · {h}h {m}m {s}s")
    } else if m > 0 {
        format!("{label} · {m}m {s}s")
    } else {
        format!("{label} · {s}s")
    }
}

struct Batch<'a> {
    db: &'a Connection,
    p: &'a Preferences,
    from: i64,
    now: i64,
    added: usize,
    updated: usize,
}

impl Batch<'_> {
    // Codex CLI history and turn completion times are only precise to a
    // second. A short pause anywhere inside that second must win.
    fn paused_second(&self, ms: i64) -> Result<bool> {
        Ok(self.db.prepare_cached(
            "SELECT EXISTS(SELECT 1 FROM pauses WHERE start<?1+1000 AND (stop IS NULL OR stop>=?1))",
        )?.query_row([ms], |r| r.get(0))?)
    }

    fn add(&mut self, mut e: Event, identity: &str) -> Result<()> {
        if e.at <= self.from || e.at > self.now + 5000 || (e.kind == "prompt" && !useful(&e.text)) {
            return Ok(());
        }
        if e.kind == "prompt" {
            e.text = privacy::original_prompt(&e.text).to_string();
            let clean = privacy::scrub(&e.text, self.p, 8192);
            let (from, to) = (e.at - 10_000, e.at + 10_000);
            if clean.is_empty() || store::forgotten_prompt(self.db, &clean, from, to)? {
                return Ok(());
            }
            let overlap=self.db.query_row("SELECT id FROM events WHERE kind IN ('prompt','voice') AND at BETWEEN ?1 AND ?2 AND text=?3
              AND (app=?4 OR source='recall') LIMIT 1",params![from,to,clean,e.app],|r|r.get::<_,i64>(0)).optional()?;
            if let Some(target) = overlap {
                self.db.execute("INSERT OR IGNORE INTO aliases SELECT ?,? WHERE NOT EXISTS (SELECT 1 FROM events WHERE identity=?1)",params![identity,target])?;
                return Ok(());
            }
        }
        if store::record(self.db, self.p, e, identity)?.is_some() {
            self.added += 1
        }
        Ok(())
    }

    fn history(&mut self, file: &Path, claude: bool) -> Result<()> {
        if !file.exists() {
            return Ok(());
        }
        let mut f = BufReader::new(fs::File::open(file)?);
        let source = if claude { "claude" } else { "codex" };
        let cursor = format!("cursor.history.{source}");
        let mut offset = store::value(self.db, &cursor)?
            .and_then(|s| s.parse::<u64>().ok())
            .unwrap_or_default();
        let size = f.get_ref().metadata()?.len();
        if offset > size || offset == 0 {
            offset = size.saturating_sub(32 * 1024 * 1024)
        }
        if offset == size {
            return Ok(());
        }
        let state = file.with_file_name("state_5.sqlite");
        let state = if !claude && state.try_exists()? {
            Some(readonly(&state)?)
        } else {
            None
        };
        // Legacy histories can lack session IDs. Only allow unbound entries if
        // there are no disabled threads they could have come from.
        let mut allow_unbound = true;
        if let Some(state) = &state {
            allow_unbound = state.query_row(
                "SELECT NOT EXISTS(SELECT 1 FROM threads WHERE memory_mode='disabled')",
                [],
                |r| r.get(0),
            )?;
        }
        f.seek(SeekFrom::Start(offset))?;
        let mut bytes = Vec::new();
        loop {
            bytes.clear();
            let n = f
                .by_ref()
                .take(2 * 1024 * 1024)
                .read_until(b'\n', &mut bytes)?;
            if n == 0 {
                break;
            }
            if !bytes.ends_with(b"\n") {
                if n == 2 * 1024 * 1024 {
                    offset += n as u64;
                    continue;
                }
                break;
            }
            offset += n as u64;
            let Ok(v) = serde_json::from_slice::<Value>(&bytes) else {
                continue;
            };
            let at = if claude {
                num(&v, "timestamp")
            } else {
                num(&v, "ts").saturating_mul(1000)
            };
            if at <= self.from || at > self.now + 5000 || !claude && self.paused_second(at)? {
                continue;
            }
            let session = text(&v, "session_id");
            let folder = if let Some(state) = &state
                && !session.is_empty()
            {
                let Some(cwd) = state.prepare_cached(
                    "SELECT cwd FROM threads WHERE id=? AND source IN ('cli','vscode','desktop','appServer')
                     AND coalesce(memory_mode,'enabled')!='disabled'",
                )?.query_row([session], |r| r.get::<_,String>(0)).optional()? else {
                    continue;
                };
                project(&cwd)
            } else if allow_unbound {
                project(text(&v, "project"))
            } else {
                continue;
            };
            let body = text(&v, if claude { "display" } else { "text" });
            let app = if claude { "Claude Code" } else { "Codex" };
            self.add(
                Event {
                    at,
                    kind: "prompt".into(),
                    source: source.into(),
                    app: app.into(),
                    project: folder,
                    text: body.into(),
                    title: format!("{app} prompt"),
                    ..Default::default()
                },
                &format!("history:{source}:{at}:{offset}"),
            )?;
        }
        store::set(self.db, &cursor, &offset.to_string())
    }

    // A turn can finish long after the cursor passes its user message. Only
    // existing desktop prompts can request a metadata refresh, never aliases.
    fn pending_threads(&self) -> Result<HashMap<String, Vec<String>>> {
        let mut query = self.db.prepare(
            "SELECT identity FROM events WHERE source='codex' AND app='Codex' AND kind='prompt'
             AND rejected=0 AND at>? AND identity GLOB 'desktop:*:*'
             AND (title='Codex prompt' OR title GLOB 'Turn ended*')",
        )?;
        let mut pending = HashMap::<String, Vec<String>>::new();
        for key in query.query_map([self.from], |r| r.get::<_, String>(0))? {
            if let Some((thread, item)) = key?
                .strip_prefix("desktop:")
                .and_then(|v| v.split_once(':'))
            {
                pending.entry(thread.into()).or_default().push(item.into());
            }
        }
        Ok(pending)
    }

    fn turn_title(&self, row: &rusqlite::Row<'_>) -> Result<String> {
        let start: Option<i64> = row.get(6)?;
        let end: Option<i64> = row.get(7)?;
        let duration = row
            .get::<_, Option<i64>>(5)?
            .filter(|ms| *ms >= 0)
            .or_else(|| end?.checked_sub(start?)?.checked_mul(1000));
        // Codex completion timestamps have only second precision.
        let finish = end
            .and_then(|t| t.checked_mul(1000))
            .or_else(|| start?.checked_mul(1000)?.checked_add(duration?));
        if let Some(ms) = finish
            && self.paused_second(ms)?
        {
            return Ok("Codex prompt".into());
        }
        Ok(outcome(&row.get::<_, String>(3)?, row.get(4)?, duration))
    }

    // Return true for a known prompt so a cursor overlap never parses it again.
    fn refresh_title(&mut self, identity: &str, at: i64, title: &str) -> Result<bool> {
        let mut lookup = self.db.prepare_cached(
            "SELECT id,title FROM events WHERE identity=? AND at=? AND rejected=0
             AND source='codex' AND app='Codex' AND kind='prompt'",
        )?;
        let Some((id, old)) = lookup
            .query_row(params![identity, at], |r| {
                Ok((r.get(0)?, r.get::<_, String>(1)?))
            })
            .optional()?
        else {
            return Ok(false);
        };
        if old != title
            && let Some(mut event) = store::by_id(self.db, id)?
        {
            event.title = title.into();
            self.updated += self
                .db
                .prepare_cached("UPDATE events SET title=?,terms=? WHERE id=?")?
                .execute(params![title, search::index(&event), id])?;
        }
        Ok(true)
    }

    fn codex(&mut self, dir: &Path) -> Result<()> {
        let file = dir.join("thread_history_1.sqlite");
        let state = dir.join("state_5.sqlite");
        if !state.exists() {
            return Ok(());
        }
        let source = readonly(&state)?;
        let key = "cursor.desktop";
        let since = store::value(self.db, key)?
            .and_then(|s| s.parse::<i64>().ok())
            .map_or(self.from, |t| self.from.max(t - 120_000));
        let conn = if file.exists() {
            Some(readonly(&file)?)
        } else {
            None
        };
        let turns = match &conn {
            Some(c) => c.query_row(
                "SELECT (SELECT count(*) FROM pragma_table_info('thread_turns') WHERE name IN
                 ('thread_id','turn_id','status','final_agent_item_id','duration_ms','started_at','completed_at'))=7
                 AND EXISTS(SELECT 1 FROM pragma_table_info('thread_items') WHERE name='turn_id')",
                [], |r| r.get::<_, bool>(0),
            )?,
            None => false,
        };
        let pending = if turns {
            self.pending_threads()?
        } else {
            HashMap::new()
        };
        let mut stmt = source.prepare(
            "SELECT id,cwd,rollout_path FROM threads WHERE source IN ('cli','vscode','desktop','appServer')
             AND (updated_at>=?1 OR id IN (SELECT value FROM json_each(?2)))
             AND coalesce(memory_mode,'enabled')!='disabled'",
        )?;
        let threads = stmt
            .query_map(
                params![
                    since / 1000,
                    serde_json::to_string(&pending.keys().collect::<Vec<_>>())?
                ],
                |r| {
                    Ok((
                        r.get::<_, String>(0)?,
                        r.get::<_, String>(1)?,
                        r.get::<_, String>(2)?,
                    ))
                },
            )?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        for (thread, cwd, rollout) in threads {
            let folder = project(&cwd);
            if let Some(conn) = &conn {
                // Older rows can update a title, but never return a message body
                // or create a new event. The final item id stays in Codex.
                let mut s = conn.prepare_cached(if turns {
                    "SELECT i.item_id,i.created_at_ms,
                     CASE WHEN i.created_at_ms>=?2 AND length(i.item_json)<2097152 THEN i.item_json END,
                     coalesce(t.status,''),coalesce(trim(t.final_agent_item_id)!='',0),
                     t.duration_ms,t.started_at,t.completed_at
                     FROM thread_items i LEFT JOIN thread_turns t ON i.thread_id=t.thread_id AND i.turn_id=t.turn_id
                     WHERE i.item_type='userMessage' AND i.thread_id=?1
                     AND (i.created_at_ms>=?2 OR i.item_id IN (SELECT value FROM json_each(?3)))"
                } else {
                    "SELECT item_id,created_at_ms,item_json FROM thread_items WHERE item_type='userMessage'
                     AND thread_id=?1 AND created_at_ms>=?2 AND length(item_json)<2097152"
                })?;
                let mut rows = if turns {
                    s.query(params![
                        thread,
                        since,
                        serde_json::to_string(&pending.get(&thread))?
                    ])?
                } else {
                    s.query(params![thread, since])?
                };
                while let Some(row) = rows.next()? {
                    let id: String = row.get(0)?;
                    let at: i64 = row.get(1)?;
                    let identity = format!("desktop:{thread}:{id}");
                    let title = if turns {
                        let title = self.turn_title(row)?;
                        if self.refresh_title(&identity, at, &title)? {
                            continue;
                        }
                        title
                    } else {
                        "Codex prompt".into()
                    };
                    let Some(raw) = row.get::<_, Option<String>>(2)? else {
                        continue;
                    };
                    let item: Value = serde_json::from_str(&raw)?;
                    let body = item["content"]
                        .as_array()
                        .into_iter()
                        .flatten()
                        .filter(|c| text(c, "type") == "text")
                        .map(|c| text(c, "text"))
                        .collect::<Vec<_>>()
                        .join("\n");
                    self.add(
                        Event {
                            at,
                            kind: "prompt".into(),
                            app: "Codex".into(),
                            source: "codex".into(),
                            title,
                            text: body,
                            project: folder.clone(),
                            ..Default::default()
                        },
                        &identity,
                    )?;
                }
            } else if let Ok(path) = Path::new(&rollout).canonicalize()
                && path.starts_with(dir.join("sessions"))
                && path.extension().is_some_and(|s| s == "jsonl")
            {
                self.rollout(&path, &thread, &folder)?;
            }
        }
        store::set(self.db, key, &self.now.to_string())
    }
    fn rollout(&mut self, path: &Path, thread: &str, folder: &str) -> Result<()> {
        let mut file = BufReader::new(fs::File::open(path)?);
        let size = file.get_ref().metadata()?.len();
        let cursor = format!("cursor.rollout.{thread}");
        let read = store::value(self.db, &cursor)?
            .and_then(|s| s.parse::<u64>().ok())
            .filter(|n| *n <= size)
            .unwrap_or_default();
        let mut start = read.max(size.saturating_sub(32 * 1024 * 1024));
        file.seek(SeekFrom::Start(start))?;
        let mut buf = Vec::new();
        loop {
            buf.clear();
            let n = file
                .by_ref()
                .take(1024 * 1024)
                .read_until(b'\n', &mut buf)?;
            if n == 0 || !buf.ends_with(b"\n") && n < 1024 * 1024 {
                break;
            }
            start += n as u64;
            if !buf.windows(12).any(|s| s == b"user_message") {
                continue;
            }
            let Ok(v) = serde_json::from_slice::<Value>(&buf) else {
                continue;
            };
            if text(&v, "type") != "event_msg" || text(&v["payload"], "type") != "user_message" {
                continue;
            }
            let at = millis(text(&v, "timestamp"));
            self.add(
                Event {
                    at,
                    kind: "prompt".into(),
                    app: "Codex".into(),
                    source: "codex".into(),
                    title: "Codex prompt".into(),
                    text: text(&v["payload"], "message").into(),
                    project: folder.into(),
                    ..Default::default()
                },
                &format!("rollout:{thread}:{at}"),
            )?;
        }
        store::set(self.db, &cursor, &start.to_string())
    }

    fn browser(&mut self, path: &Path, safari: bool, unlink: bool) -> Result<()> {
        if !path.exists() {
            return Ok(());
        }
        let conn = readonly(path)?;
        if unlink {
            fs::remove_file(path)?;
        }
        let app = if safari { "Safari" } else { "Google Chrome" };
        let cursor = format!("cursor.browser.{app}");
        let since = store::value(self.db, &cursor)?
            .and_then(|s| s.parse::<i64>().ok())
            .unwrap_or(0)
            .max(self.from);
        let mut stmt=conn.prepare(if safari {
            "SELECT CAST((v.visit_time+978307200)*1000 AS INTEGER),i.url,coalesce(v.title,'') FROM history_visits v JOIN history_items i ON v.history_item=i.id WHERE v.visit_time>(?1/1000.0-978307200) ORDER BY v.visit_time DESC LIMIT 20000"
        } else {
            "SELECT last_visit_time/1000-11644473600000,url,coalesce(title,'') FROM urls WHERE last_visit_time>(?1+11644473600000)*1000 AND hidden=0 ORDER BY last_visit_time DESC LIMIT 20000"
        })?;
        let mut rows = stmt.query([since])?;
        let live = store::Seen::since(self.db, since)?;
        let mut newest = since;
        while let Some(r) = rows.next()? {
            let at: i64 = r.get(0)?;
            if at > self.now + 5000 {
                continue;
            }
            newest = newest.max(at);
            let link: String = r.get(1)?;
            let Ok(u) = url::Url::parse(&link) else {
                continue;
            };
            let host = u.host_str().unwrap_or_default();
            if privacy::chat_host(host) {
                // A history entry is not evidence that a chat was visible.
                continue;
            }
            if privacy::mail_host(host) {
                if !self.p.mail
                    || (host == "mail.google.com" && !u.fragment().is_some_and(|s| s.contains('/')))
                {
                    continue;
                }
            } else if !self.p.browser || privacy::social(host) && !u.path().contains("/status/") {
                continue;
            }
            let title: String = r.get(2)?;
            if title.trim().is_empty() {
                continue;
            }
            let Some(link) = privacy::clean_url(&link, self.p) else {
                continue;
            };
            if live.has(self.db, &link, at)? {
                continue;
            }
            self.add(
                Event {
                    at,
                    kind: "page".into(),
                    app: app.into(),
                    source: "browser".into(),
                    text: String::new(),
                    title,
                    url: link,
                    ..Default::default()
                },
                &format!("visit:{app}:{at}"),
            )?;
        }
        if newest > since {
            store::set(self.db, &cursor, &newest.to_string())?
        }
        Ok(())
    }
}

// A terminal can show "thread name | directory" without the word Codex.
// Check only a name that is already on screen. Return no thread data and
// never open the transcript. Older or unknown database layouts fail closed.
pub fn named_codex(p: &Preferences, home: &Path, label: &str, since: i64) -> bool {
    let Some((name, folder)) = label.rsplit_once(" | ") else {
        return false;
    };
    if p.paused
        || !p.agents
        || !p.assist
        || !home.is_absolute()
        || p.excluded_apps
            .iter()
            .any(|a| a.eq_ignore_ascii_case("Codex"))
        || !(5..=220).contains(&name.len())
        || folder.is_empty()
        || folder.len() > 130
        || folder.contains('/')
        || label.chars().any(char::is_control)
        || privacy::sensitive(label)
        || privacy::risky(label)
        || label.contains("://")
    {
        return false;
    }
    let path = home.join(".codex/state_5.sqlite");
    let Ok(source) = readonly(&path) else {
        return false;
    };
    source
        .query_row(
            "SELECT count(*)=1 AND coalesce(min(archived=0 AND memory_mode='enabled'),0)
        FROM threads WHERE updated_at>=?1 AND source IN ('cli','vscode','appServer')
        AND name=?2 AND substr(cwd,-(length(?3)+1))='/'||?3",
            params![(since + 999) / 1000, name, folder],
            |row| row.get::<_, bool>(0),
        )
        .unwrap_or(false)
}

pub fn sync(
    db: &mut Connection,
    p: &Preferences,
    now: i64,
    home: &Path,
    snapshot: &str,
    scope: &str,
) -> Result<Value> {
    if p.paused {
        return Ok(json!({"added":0,"updated":0,"errors":[]}));
    }
    if !home.is_absolute() {
        return Err("Athren Recall needs your Mac home directory.".into());
    }
    let from = store::start(db, now, p)?;
    let tx = db.transaction()?;
    let mut batch = Batch {
        db: &tx,
        p,
        from,
        now,
        added: 0,
        updated: 0,
    };
    let mut errors = Vec::new();
    let mut attempt = |name: &str, result: Result<()>| {
        if let Err(e) = result {
            errors.push(format!("{name} · {e}"))
        }
    };
    if scope != "browser" && p.agents {
        if !p
            .excluded_apps
            .iter()
            .any(|a| a.eq_ignore_ascii_case("Codex"))
        {
            attempt("Codex", batch.codex(&home.join(".codex")));
            attempt(
                "Codex CLI",
                batch.history(&home.join(".codex/history.jsonl"), false),
            );
        }
        attempt(
            "Claude Code",
            batch.history(&home.join(".claude/history.jsonl"), true),
        );
    }
    if scope != "agents" && (p.browser || p.mail) {
        if !snapshot.is_empty() {
            let file = Path::new(snapshot);
            let our_snapshot = file.parent()
                == Some(
                    home.join("Library/Application Support/Athren Recall")
                        .as_path(),
                )
                && file.file_name().and_then(|f| f.to_str()).is_some_and(|s| {
                    s.starts_with("Read-") && s.ends_with(".sqlite") && s.len() == 48
                });
            attempt("Chrome", batch.browser(file, false, our_snapshot))
        }
        let safari = home.join("Library/Safari/History.db");
        if p.safari {
            attempt("Safari", batch.browser(&safari, true, false))
        }
    }
    let added = batch.added;
    let updated = batch.updated;
    tx.commit()?;
    Ok(json!({"added":added,"updated":updated,"errors":errors}))
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn terminal_label_requires_one_recent_permitted_named_thread() -> Result<()> {
        let home = std::env::temp_dir().join(format!("recall-label-{}", std::process::id()));
        fs::create_dir(&home)?;
        let dir = home.join(".codex");
        fs::create_dir(&dir)?;
        let mut p = Preferences::default();
        let label = "Implement navigation | dashboard";
        assert!(!named_codex(&p, &home, label, 10_000));
        let c = Connection::open(dir.join("state_5.sqlite"))?;
        assert!(!named_codex(&p, &home, label, 10_000));
        c.execute_batch("CREATE TABLE threads(name TEXT,cwd TEXT,source TEXT,updated_at INTEGER,memory_mode TEXT,archived INTEGER);
            INSERT INTO threads VALUES('Implement navigation','/tmp/dashboard','vscode',11,'enabled',0)")?;
        assert!(named_codex(&p, &home, label, 10_000));
        for invalid in [
            "zsh | dashboard",
            "Implement navigation | board",
            "Implement navigation | /tmp/dashboard",
            "Implement navigation | Desktop",
        ] {
            assert!(!named_codex(&p, &home, invalid, 10_000));
        }
        assert!(!named_codex(&p, &home, label, 12_000));
        p.agents = false;
        assert!(!named_codex(&p, &home, label, 10_000));
        p.agents = true;
        p.assist = false;
        assert!(!named_codex(&p, &home, label, 10_000));
        p.assist = true;
        p.paused = true;
        assert!(!named_codex(&p, &home, label, 10_000));
        p.paused = false;
        p.excluded_apps.push("codex".into());
        assert!(!named_codex(&p, &home, label, 10_000));
        p.excluded_apps.clear();
        for sql in [
            "UPDATE threads SET archived=1",
            "UPDATE threads SET archived=0,memory_mode='disabled'",
            "UPDATE threads SET memory_mode='enabled';INSERT INTO threads SELECT * FROM threads",
        ] {
            c.execute_batch(sql)?;
            assert!(!named_codex(&p, &home, label, 10_000));
        }
        drop(c);
        fs::remove_dir_all(home)?;
        Ok(())
    }

    #[test]
    fn codex_outcome_uses_confirmed_turn_metadata() {
        assert_eq!(
            outcome("completed", true, Some(183_500)),
            "Reply received · 3m 4s"
        );
        assert_eq!(outcome("completed", false, None), "Turn ended");
        assert_eq!(
            outcome("interrupted", true, Some(3_723_100)),
            "Interrupted · 1h 2m 3s"
        );
        assert_eq!(outcome("failed", true, Some(1_499)), "Failed · 1s");
        assert_eq!(outcome("inProgress", true, Some(100)), "Codex prompt");
        assert_eq!(outcome("unknown", true, None), "Codex prompt");
    }

    #[test]
    fn codex_outcomes_backfill_and_follow_late_turns_without_replaying_messages() -> Result<()> {
        const NOW: i64 = 1_800_000_000_000;
        let home = std::env::temp_dir().join(format!("recall-turns-{}", std::process::id()));
        fs::create_dir(&home)?;
        let dir = home.join(".codex");
        fs::create_dir(&dir)?;
        let state = Connection::open(dir.join("state_5.sqlite"))?;
        state.execute_batch(
            "CREATE TABLE threads(id TEXT PRIMARY KEY,cwd TEXT,source TEXT,updated_at INTEGER,rollout_path TEXT,memory_mode TEXT);
             INSERT INTO threads VALUES('old','/dev/app','desktop',1800000000,'','enabled'),
             ('new','/dev/app','vscode',1800000300,'','enabled'),('off','/dev/app','cli',1800000300,'','disabled');",
        )?;
        let items = Connection::open(dir.join("thread_history_1.sqlite"))?;
        items.execute_batch(
            "CREATE TABLE thread_items(thread_id TEXT,turn_id TEXT,item_type TEXT,item_id TEXT,created_at_ms INTEGER,item_json TEXT);",
        )?;
        let item = |thread: &str, turn: &str, at: i64, body: &str| {
            items.execute(
                "INSERT INTO thread_items VALUES(?,?,'userMessage',?,?,?)",
                params![
                    thread,
                    turn,
                    format!("msg-{turn}"),
                    at,
                    json!({"content":[{"type":"text","text":body}]}).to_string()
                ],
            )
        };
        let mut db = store::open(Path::new(":memory:"), &"a".repeat(64), false)?;
        let mut prefs = Preferences::default();
        let run = |db: &mut Connection,
                   p: &Preferences,
                   delta: i64,
                   added: i64,
                   updated: i64|
         -> Result<()> {
            let report = sync(db, p, NOW + delta, &home, "", "agents")?;
            assert_eq!(report, json!({"added":added,"updated":updated,"errors":[]}));
            Ok(())
        };
        let title = |db: &Connection, text: &str| {
            db.query_row("SELECT title FROM events WHERE text=?", [text], |r| {
                r.get::<_, String>(0)
            })
        };
        item("old", "1", NOW - 5000, "Original prompt")?;
        run(&mut db, &prefs, 0, 1, 0)?;
        run(&mut db, &prefs, 300_000, 0, 0)?;
        assert_eq!(title(&db, "Original prompt")?, "Codex prompt");
        // A legacy install already has this prompt. Even malformed old bodies
        // and agent items must never be parsed during metadata backfill.
        items.execute_batch(
            "UPDATE thread_items SET item_json='broken';
             INSERT INTO thread_items VALUES('new','2','agentMessage','reply',1800000290000,'broken');
             CREATE TABLE thread_turns(thread_id TEXT,turn_id TEXT,status TEXT,final_agent_item_id TEXT,
             started_at INTEGER,completed_at INTEGER,duration_ms INTEGER,PRIMARY KEY(thread_id,turn_id));
             INSERT INTO thread_turns VALUES
             ('old','1','completed','reply',1799999995,1799999998,NULL),
             ('new','1','completed',NULL,NULL,NULL,NULL),
             ('new','2','interrupted',NULL,NULL,NULL,1300),
             ('new','3','failed',NULL,NULL,NULL,NULL),
             ('new','4','inProgress',NULL,1800000290,NULL,NULL),
             ('new','5','inProgress',NULL,1800000290,NULL,NULL),
             ('new','6','completed','reply',NULL,NULL,NULL),
             ('new','7','inProgress',NULL,NULL,NULL,NULL);",
        )?;
        item("old", "skip", NOW - 9000, "Unimported old prompt")?;
        item("off", "1", NOW + 290_000, "Excluded thread")?;
        for (i, body) in [
            "No reply",
            "Stopped",
            "Error",
            "Pending",
            "During pause",
            "Dictated",
            "Forget",
        ]
        .iter()
        .enumerate()
        {
            item("new", &(i + 1).to_string(), NOW + 290_000, body)?;
        }
        let voice = Event {
            at: NOW + 290_000,
            kind: "voice".into(),
            source: "recall".into(),
            app: "Athren Recall".into(),
            title: "Voice".into(),
            text: "Dictated".into(),
            ..Default::default()
        };
        store::record(&db, &prefs, voice, "voice:test")?;
        run(&mut db, &prefs, 310_000, 6, 1)?;
        assert_eq!(title(&db, "Original prompt")?, "Reply received · 3s");
        assert_eq!(title(&db, "No reply")?, "Turn ended");
        assert_eq!(title(&db, "Stopped")?, "Interrupted · 1s");
        assert_eq!(title(&db, "Error")?, "Failed");
        assert_eq!(title(&db, "Pending")?, "Codex prompt");
        assert_eq!(title(&db, "Dictated")?, "Voice");
        assert!(title(&db, "Unimported old prompt").optional()?.is_none());
        assert!(title(&db, "Excluded thread").optional()?.is_none());
        let forgotten = db.query_row("SELECT id FROM events WHERE text='Forget'", [], |r| {
            r.get(0)
        })?;
        store::forget(&db, forgotten)?;
        run(&mut db, &prefs, 600_000, 0, 0)?;
        items.execute_batch(
            "UPDATE thread_items SET item_json='broken';
             UPDATE thread_turns SET status='completed',final_agent_item_id='reply',completed_at=1800000650
             WHERE turn_id IN ('4','5','7') AND thread_id='new';",
        )?;
        prefs.paused = true;
        store::configure(&mut db, prefs.clone(), NOW + 640_000)?;
        run(&mut db, &prefs, 660_000, 0, 0)?;
        prefs.paused = false;
        store::configure(&mut db, prefs.clone(), NOW + 670_000)?;
        items.execute(
            "UPDATE thread_turns SET completed_at=1800000700 WHERE turn_id='4'",
            [],
        )?;
        state.execute(
            "UPDATE threads SET memory_mode='disabled' WHERE id='new'",
            [],
        )?;
        run(&mut db, &prefs, 710_000, 0, 0)?;
        state.execute(
            "UPDATE threads SET memory_mode='enabled' WHERE id='new'",
            [],
        )?;
        run(&mut db, &prefs, 720_000, 0, 1)?;
        run(&mut db, &prefs, 730_000, 0, 0)?;
        assert_eq!(title(&db, "Pending")?, "Reply received · 6m 50s");
        assert_eq!(title(&db, "During pause")?, "Codex prompt");
        assert!(store::by_id(&db, forgotten)?.is_none());
        assert_eq!(
            store::list(&db, "received", "prompts", (0, 0), NOW + 730_000, 10)?.len(),
            2
        );
        items.execute(
            "UPDATE thread_turns SET final_agent_item_id='late' WHERE thread_id='new' AND turn_id='1'", [],
        )?;
        prefs.excluded_apps.push("codex".into());
        run(&mut db, &prefs, 740_000, 0, 0)?;
        prefs.excluded_apps.clear();
        run(&mut db, &prefs, 750_000, 0, 1)?;
        assert_eq!(title(&db, "No reply")?, "Reply received");
        assert!(store::list(&db, "ended", "prompts", (0, 0), NOW + 750_000, 10)?.is_empty());
        drop(items);
        drop(state);
        fs::remove_dir_all(home)?;
        Ok(())
    }
}
