mod collection;
mod evaluation;
mod fuzzy;
mod import;
mod privacy;
mod ranking;
mod search;
mod sessions;
mod store;

use chrono::Utc;
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};
use std::ffi::{CStr, CString, c_char};
use std::path::Path;
use std::sync::Mutex;

type Result<T> = std::result::Result<T, Box<dyn std::error::Error>>;

#[derive(Default, Debug, Serialize, Deserialize, Clone)]
#[serde(default)]
struct Event {
    id: i64,
    at: i64,
    kind: String,
    app: String,
    title: String,
    text: String,
    url: String,
    project: String,
    source: String,
    pinned: bool,
    rejected: bool,
    shared: bool,
    uses: i64,
    parent: Option<i64>,
}

#[derive(Serialize, Deserialize, Debug, Clone)]
#[serde(default)]
struct Preferences {
    // Database provenance only. A settings round trip must not lower it.
    #[serde(skip)]
    unverified_web_through: i64,
    paused: bool,
    days: i64,
    activity: bool,
    snippets: bool,
    visible_text: bool,
    screenshots: bool,
    browser: bool,
    safari: bool,
    mail: bool,
    agents: bool,
    custom_agents: std::collections::BTreeMap<String, String>,
    custom_browsers: std::collections::BTreeMap<String, String>,
    excluded_apps: Vec<String>,
    excluded_domains: Vec<String>,
    instant: bool,
    assist: bool,
    auto_insert: bool,
    destinations: bool,
    semantics: bool,
    hooks: bool,
    mcp: bool,
    scope: String,
    // One-click access: each connected agent works in its own project folder.
    everywhere: bool,
    cross_project: bool,
    // Endorsed memories and the user's own agent prompts count as shared.
    agent_memory: bool,
    // Agents may propose memories that wait for the user's endorsement.
    agent_save: bool,
    library: bool,
    repositories: Option<Vec<String>>,
    visuals: bool,
    learning: bool,
    daily_review: bool,
    auto_send: Vec<String>,
    calls: bool,
    // Separate consent for each CLI when the local judge is unsure.
    ask_claude: bool,
    ask_codex: bool,
    // The draft key types a reply in the user's own style. On by default; off forgets the learned style.
    replies: bool,
    codex_replies: bool,
    // The modifier tapped for a draft: right_option_tap (one tap), or option, left_option, right_option, control (two).
    reply_key: String,
    // A chat or Claude Code window that waits for an answer goes to Claude before the tap. Off unless the user turns it on.
    replies_ahead: bool,
    // The same on a phone's hotspot. Off unless the user turns it on.
    replies_hotspot: bool,
}
impl Default for Preferences {
    fn default() -> Self {
        Self {
            unverified_web_through: 0,
            paused: false,
            days: 30,
            activity: true,
            snippets: true,
            visible_text: true,
            screenshots: true,
            browser: false,
            safari: false,
            mail: true,
            agents: true,
            custom_agents: Default::default(),
            custom_browsers: Default::default(),
            excluded_apps: vec![],
            excluded_domains: vec![],
            instant: false,
            assist: true,
            auto_insert: false,
            destinations: true,
            semantics: true,
            hooks: false,
            mcp: false,
            scope: String::new(),
            everywhere: false,
            cross_project: false,
            agent_memory: false,
            agent_save: false,
            library: true,
            repositories: None,
            visuals: false,
            learning: true,
            daily_review: false,
            auto_send: vec![],
            calls: true,
            ask_claude: false,
            ask_codex: false,
            replies: true,
            codex_replies: false,
            reply_key: "right_option_tap".into(),
            replies_ahead: false,
            replies_hotspot: false,
        }
    }
}
#[derive(Serialize, Deserialize, Default, Debug)]
#[serde(default)]
struct Profile {
    text: String,
    at: i64,
    facts: Vec<ProfileFact>,
    dropped: Vec<String>,
    tried: Vec<String>,
}
#[derive(Serialize, Deserialize, Default, Debug)]
#[serde(default)]
struct ProfileFact {
    key: String,
    line: String,
    seen: i64,
    basis: String,
    at: i64,
}
fn text<'a>(v: &'a Value, name: &str) -> &'a str {
    v[name].as_str().unwrap_or_default()
}
fn num(v: &Value, name: &str) -> i64 {
    v[name].as_i64().unwrap_or_default()
}

fn dispatch(db: &mut Connection, r: Value) -> Result<Value> {
    let now = Utc::now().timestamp_millis();
    let p = store::prefs(db)?;
    let id = num(&r, "id");
    let q = text(&r, "query");
    // The draft can predate an asynchronous read. It can only narrow
    // evidence, never turn back the clock for retention or permissions.
    let through = r["through"].as_i64().unwrap_or(now).clamp(0, now);
    match text(&r, "op") {
        "preferences" => Ok(json!(p)),
        // The user's own messages per platform, learned on this Mac for reply drafts. Kept only while replies are on.
        "replyStyle" => Ok(match store::value(db, "reply_style")? {
            Some(v) if p.replies && !p.paused => serde_json::from_str(&v)?,
            _ => Value::Null,
        }),
        "saveReplyStyle" => {
            if !p.replies || p.paused {
                return Ok(json!(false));
            }
            let v = serde_json::to_string(&r["style"])?;
            if !r["style"].is_object() || v.len() > 400_000 {
                return Err("The writing style could not be saved.".into());
            }
            store::set(db, "reply_style", &v)?;
            Ok(json!(true))
        }
        // About you: written from local history until the user edits it, theirs from then on.
        // About you: the user's text plus the fact lines Recall added and he left as they are.
        "profile" => {
            if r["agent"] == true && (!p.mcp || p.paused) {
                return Err("Agent access is off or paused. Enable it in Athren Recall.".into());
            }
            Ok(json!(store::profile(db)?))
        }
        "setProfile" => {
            let next: Profile = serde_json::from_value(r["profile"].clone())?;
            if next.text.chars().count() > 4000
                || next.facts.len() > 32
                || next.dropped.len() + next.tried.len() > 1000
            {
                return Err("Keep About you under 4,000 characters.".into());
            }
            // Recall's hourly look writes from the text it read: never over an edit saved meanwhile.
            if let Some(base) = r["base"].as_str()
                && store::profile(db)?.map(|p| p.text).unwrap_or_default() != base
            {
                return Ok(json!(false));
            }
            store::set(db, "profile", &serde_json::to_string(&next)?)?;
            Ok(json!(true))
        }
        "reviewRecord" => evaluation::record(db, &r, now, false),
        "reviewDay" => evaluation::day(db, &p, &r, now),
        "reviewReset" => {
            let tx = db.transaction()?;
            evaluation::clear(&tx, now)?;
            tx.commit()?;
            Ok(json!(true))
        }
        "rankingFeedback" | "rankingStats" | "resetRanking" => ranking::perform(db, &p, &r, now),
        "dictionary" => {
            if !p.learning || p.paused {
                return Ok(json!([]));
            }
            if store::value(db, "dictionary")?.is_none() {
                let tx = db.transaction()?;
                for (heard, fixed) in [
                    ("Ethrin", "Athren"),
                    ("Athron", "Athren"),
                    ("clawed code", "Claude Code"),
                    ("Kodex", "Codex"),
                    ("SQ light", "SQLite"),
                    ("pool request", "pull request"),
                ] {
                    if tx.query_row("SELECT EXISTS(SELECT 1 FROM events WHERE kind='correction' AND lower(title)=lower(?))",[heard],|r|r.get::<_,bool>(0))? {continue;}
                    let mut e = Event {
                        at: now,
                        kind: "correction".into(),
                        app: "Athren Recall".into(),
                        title: heard.into(),
                        text: fixed.into(),
                        source: "memory".into(),
                        ..Default::default()
                    };
                    if privacy::prepare(&mut e, &p)
                        && let Some(id) =
                            store::insert(&tx, &e, &format!("spelling:{heard}"), None)?
                    {
                        tx.execute("UPDATE events SET pinned=1 WHERE id=?", [id])?;
                    }
                }
                store::set(&tx, "dictionary", "1")?;
                tx.commit()?;
            }
            Ok(json!(store::list(db, "", "dictionary", (0, 0), now, 60)?))
        }
        "configure" => Ok(json!(store::configure(
            db,
            serde_json::from_value(r["preferences"].clone())?,
            now
        )?)),
        "clear" => {
            store::clear(db, now)?;
            Ok(json!(true))
        }
        "forget" => {
            let tx = db.transaction()?;
            store::forget(&tx, id)?;
            tx.commit()?;
            Ok(json!(true))
        }
        "pin" | "reject" | "share" | "used" | "edit" | "details" | "patterns" | "clip"
        | "versions" | "webClip" | "agentSearch" | "agentFetch" | "agentRecent"
        | "agentHistory" | "neighbors" | "saveMemory" | "permitted" => {
            collection::perform(db, &p, &r, now)
        }
        "get" if r.get("commit").is_some() => Ok(json!(collection::at_commit(
            db,
            &p,
            id,
            text(&r, "commit")
        )?)),
        "get" => Ok(json!(
            store::by_id(db, id)?.filter(|e| collection::readable(db, e, &p))
        )),
        "checkSources" => {
            let entries: Vec<Event> = serde_json::from_value(r["entries"].clone())?;
            if p.paused || entries.len() > 8 {
                return Ok(json!(false));
            }
            for entry in entries {
                if !collection::current(db, &entry, &p, now)? {
                    return Ok(json!(false));
                }
            }
            Ok(json!(true))
        }
        "passages" => {
            // A single visible pane is one transaction. Each row remains an
            // independent observation for search, approval and forgetting.
            let view: Event = serde_json::from_value(r["event"].clone())?;
            let rows: Vec<String> = serde_json::from_value(r["rows"].clone())?;
            if view.kind != "message"
                || view.source != "screen"
                || rows.len() > 32
                || rows
                    .iter()
                    .any(|t| t.chars().count() > 8192 || t.trim().is_empty())
            {
                return Err("Invalid visible message pane.".into());
            }
            if rows.is_empty()
                || p.paused
                || !p.activity
                || !p.visible_text
                || view.at <= store::start_live(db, now, &p)?
                || view.at > now + 1000
            {
                return Ok(json!([]));
            }
            let mut stored = Vec::new();
            let stamp = Utc::now().timestamp_nanos_opt().unwrap_or_default();
            let tx = db.transaction()?;
            if r["conversation"] == true {
                // One item per chat: the visible lines join that chat's item in order.
                let saved =
                    store::conversation(&tx, &p, &view, &rows, r["partial"] == true, stamp)?;
                tx.commit()?;
                return Ok(json!(saved.into_iter().collect::<Vec<_>>()));
            }
            for (i, body) in rows.into_iter().enumerate() {
                let e = Event {
                    at: view.at,
                    kind: "message".into(),
                    app: view.app.clone(),
                    title: view.title.clone(),
                    url: view.url.clone(),
                    source: "screen".into(),
                    text: body,
                    ..Event::default()
                };
                let key = format!("screen:{}:message:{stamp}:{i}", e.at);
                if let Some(id) = store::record(&tx, &p, e, &key)? {
                    if r["partial"] == true {
                        tx.execute(
                            "INSERT INTO details(id,data) VALUES(?, '{\"partial\":true}')",
                            [id],
                        )?;
                    }
                    if let Some(saved) = store::by_id(&tx, id)? {
                        stored.push(saved);
                    }
                }
            }
            tx.commit()?;
            Ok(json!(stored))
        }
        "add" => {
            let mut e: Event = serde_json::from_value(r["event"].clone())?;
            if !matches!(
                e.kind.as_str(),
                "prompt"
                    | "voice"
                    | "note"
                    | "click"
                    | "focus"
                    | "page"
                    | "selection"
                    | "post"
                    | "mail"
                    | "message"
            ) {
                return Err("Unknown activity.".into());
            }
            if !matches!(e.source.as_str(), "screen" | "recall") {
                return Err("Unknown origin.".into());
            }
            e.shared = false;
            e.rejected = false;
            e.pinned = false;
            if p.paused
                || (e.source == "screen" && !p.activity)
                || (!p.agents && matches!(e.kind.as_str(), "prompt" | "voice"))
            {
                return Ok(Value::Null);
            }
            let floor = store::start_live(db, now, &p)?;
            if e.kind == "message" {
                // A delayed viewport still belongs to the day it was visible.
                // Never re-date a sample past a pause, clear or retention cutoff.
                if e.source != "screen" || e.at <= floor || e.at > now + 1000 {
                    return Ok(Value::Null);
                }
            } else if e.at <= 0
                || e.at > now + 60_000
                || (r["late"] != true && now.abs_diff(e.at) > 60_000)
            {
                e.at = now
            }
            if e.at < floor {
                return Ok(Value::Null);
            }
            let key = format!(
                "{}:{}:{}:{}",
                e.source,
                e.at,
                e.kind,
                Utc::now().timestamp_nanos_opt().unwrap_or_default()
            );
            let tx = db.transaction()?;
            let draft = e.source == "recall" && matches!(e.kind.as_str(), "prompt" | "voice");
            let screen = e.source == "screen";
            let result = store::record(&tx, &p, e, &key)?;
            if screen && let Some(visit) = result {
                store::replace_visit(&tx, num(&r, "replacing"), visit)?;
            }
            if draft && let Some(prompt) = result {
                store::replace_receipt(&tx, num(&r, "replacing"), prompt)?;
                for (i, link) in r["references"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .take(4)
                    .enumerate()
                {
                    let mut source = num(link, "id");
                    // Reviewing a single excerpt never authorizes retaining
                    // the full message as a reusable prompt attachment.
                    if source > 0 {
                        let expected: Event = serde_json::from_value(link.clone())?;
                        if privacy::private_chat(&expected)
                            || !collection::current(&tx, &expected, &p, now)?
                        {
                            continue;
                        }
                    }
                    if source == 0 && p.activity && text(link, "source") == "screen" {
                        let mut point: Event = serde_json::from_value(link.clone())?;
                        if !matches!(point.kind.as_str(), "click" | "page" | "post")
                            || point.at > now + 1000
                            || now.abs_diff(point.at) > 300_000
                        {
                            continue;
                        }
                        if point.kind == "click" {
                            point.kind = "point".into();
                        }
                        if !privacy::prepare(&mut point, &p) || privacy::private_chat(&point) {
                            continue;
                        }
                        let Some(id) =
                            store::insert(&tx, &point, &format!("{key}:point:{i}"), Some(prompt))?
                        else {
                            continue;
                        };
                        source = id;
                    }
                    let cue = privacy::scrub(text(link, "cue"), &p, 72);
                    if tx.execute("INSERT OR IGNORE INTO attached(prompt,source,cue) SELECT ?1,id,?3 FROM events WHERE id=?2 AND rejected=0 AND (id<?1 OR parent=?1)",rusqlite::params![prompt,source,cue])?==1{
                        tx.execute("UPDATE events SET uses=uses+1 WHERE id=?",[source])?;
                    }
                }
            }
            tx.commit()?;
            Ok(json!(result))
        }
        "attached" => {
            let mut query=db.prepare(&format!("SELECT {},a.cue FROM attached a JOIN events e ON e.id=a.source WHERE prompt=? ORDER BY a.rowid LIMIT 4",store::COLUMNS))?;
            let mut items = Vec::new();
            for row in query.query_map([id], |row| {
                Ok((store::event(row)?, row.get::<_, String>("cue")?))
            })? {
                let (event, cue) = row?;
                if !privacy::private_chat(&event) && collection::for_draft(db, &event, &p, now) {
                    let mut e = json!(event);
                    e["cue"] = json!(cue);
                    items.push(e);
                }
            }
            Ok(json!(items))
        }
        "libraryProjects" => Ok(json!(store::projects(db)?)),
        "workSessions" => Ok(json!(store::work_sessions(
            db,
            num(&r, "after"),
            (num(&r, "before"), num(&r, "beforeId")),
            now,
            num(&r, "limit")
        )?)),
        "sessionTail" => Ok(json!(store::session_tail(
            db,
            q,
            (text(&r, "filter"), r["pinned"] == true),
            (num(&r, "after"), num(&r, "afterId")),
            (num(&r, "before"), num(&r, "beforeId")),
            now,
        )?)),
        "list" if r["exact"] == true => Ok(json!(store::list_words(
            db,
            q,
            text(&r, "filter"),
            now,
            num(&r, "limit")
        )?)),
        "list" => {
            let filter = text(&r, "filter");
            let shots = if filter == "screenshots" {
                if !p.activity || !p.screenshots || p.paused || !r["screenshotIds"].is_array() {
                    return Ok(json!([]));
                }
                Some(r["screenshotIds"].to_string())
            } else {
                None
            };
            let scope = shots.as_deref().unwrap_or_else(|| text(&r, "project"));
            let rows = store::list_since(
                db,
                q,
                (filter, scope, r["pinned"] == true),
                (num(&r, "after"), num(&r, "afterId")),
                (num(&r, "before"), num(&r, "beforeId")),
                now,
                num(&r, "limit"),
            )?;
            Ok(json!(rows))
        }
        "summary" => {
            let [total, today, prompts, pinned, earliest]: [i64; 5] = if r["hoursOnly"] == true {
                [0; 5]
            } else {
                db.query_row(
                    "SELECT COUNT(*),COUNT(*) FILTER(WHERE at>=unixepoch('now','localtime','start of day','utc')*1000),
                     COUNT(*) FILTER(WHERE kind IN ('voice','prompt')),COUNT(*) FILTER(WHERE pinned=1),ifnull(min(at),0)
                     FROM events WHERE source NOT IN ('library','memory') AND rejected=0 AND kind!='redraw'",
                    [],
                    |r| Ok([r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?, r.get(4)?]),
                )?
            };
            let mut hours = [0; 24];
            let mut stmt = db.prepare(
                "SELECT (at-?1)/3600000,COUNT(*) FROM events WHERE at>=?1 AND at<?2 AND source NOT IN ('library','memory') AND rejected=0 AND kind!='redraw' GROUP BY 1",
            )?;
            for row in stmt.query_map([now - store::DAY, now], |r| {
                Ok((r.get::<_, u32>(0)?, r.get::<_, i64>(1)?))
            })? {
                let (index, count) = row?;
                if index < 24 {
                    hours[index as usize] = count
                }
            }
            Ok(
                json!({"total":total,"today":today,"prompts":prompts,"pinned":pinned,"earliest":earliest,"hours":hours,"asOf":now}),
            )
        }
        "recall" => Ok(json!(search::recall_through(
            db,
            q,
            text(&r, "project"),
            now,
            through,
            num(&r, "point"),
            false
        )?)),
        "seen" if r["withWindow"] == true => {
            let since = r["since"].as_i64().unwrap_or(0).clamp(0, through);
            let want = serde_json::from_value(r["want"].clone()).unwrap_or_default();
            Ok(json!(search::seen_window(
                db, q, now, through, since, &want
            )?))
        }
        "seen" => Ok(json!(search::seen(db, q, now, through)?)),
        "sessions" => sessions::perform(db, &p, &r, now),
        "hook" => {
            if !p.hooks || p.paused {
                return Ok(Value::Null);
            }
            Ok(search::hook(db, q, text(&r, "project"), now)?)
        }
        "namedCodex" => Ok(json!(import::named_codex(
            &p,
            Path::new(text(&r, "home")),
            text(&r, "label"),
            store::start(db, now, &p)?.max(now - store::DAY)
        ))),
        "trim" => {
            let clean = store::clean_time(db, now)?;
            Ok(json!(store::trim(db, clean, p.days, store::STORE_LIMIT)?))
        }
        "keptSince" => Ok(json!(
            store::kept_since(db, now, p.days)?
                .map(|at| json!({"at":at,"bytes":store::STORE_LIMIT}))
        )),
        // The pictures on disk are cleaned up by the same time (Shots.prune), also when nothing can be written.
        "cleanTime" => Ok(json!(store::clean_time(db, now)?)),
        "sync" => {
            let clean = store::clean_time(db, now)?;
            store::expire(db, clean, p.days)?;
            let trimming = store::trim(db, clean, p.days, store::STORE_LIMIT)?;
            if p.paused {
                return Ok(json!({"added":0,"errors":[],"trimming":trimming}));
            }
            let mut report = import::sync(
                db,
                &p,
                now,
                Path::new(text(&r, "home")),
                text(&r, "snapshot"),
                text(&r, "scope"),
            )?;
            report["trimming"] = json!(trimming);
            Ok(report)
        }
        _ => Err("Unknown Athren Recall command.".into()),
    }
}

pub struct Engine {
    db: Mutex<Connection>,
    // The agent's normal connection remains query_only. Only the fixed,
    // content-free counter operation can reach this optional handle.
    counters: Option<Mutex<Connection>>,
}

/// # Safety
/// Pass a NUL-terminated UTF-8 URL. Invalid input is ineligible for capture.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_recovery_url(raw: *const c_char) -> i32 {
    if raw.is_null() {
        return 1;
    }
    let url = unsafe { CStr::from_ptr(raw) }
        .to_str()
        .ok()
        .and_then(|s| url::Url::parse(s).ok());
    i32::from(url.as_ref().is_none_or(privacy::recovery_url))
}

/// # Safety
/// Pass NUL-terminated UTF-8 labels for a proposed screenshot. A missing or
/// unreadable label set cannot authorize a capture.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_sensitive_visual(labels: *const c_char) -> i32 {
    if labels.is_null() {
        return 1;
    }
    let labels = unsafe { CStr::from_ptr(labels) }.to_str();
    i32::from(labels.map(privacy::sensitive_visual).unwrap_or(true))
}

/// # Safety
/// Pass NUL-terminated UTF-8 text for a prompt to a coding agent. Invalid input is taken to hold a secret.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_secret_value(text: *const c_char) -> i32 {
    if text.is_null() {
        return 1;
    }
    let text = unsafe { CStr::from_ptr(text) }.to_str();
    i32::from(text.map(privacy::secret_value).unwrap_or(true))
}

/// # Safety
/// Pass a NUL-terminated UTF-8 link. 1 when today's rules drop a part of it, or all; an older row can still have that.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_secret_link(link: *const c_char) -> i32 {
    if link.is_null() {
        return 1;
    }
    let link = unsafe { CStr::from_ptr(link) }.to_str();
    i32::from(link.map(privacy::secret_link).unwrap_or(true))
}

/// # Safety
/// Pass a NUL-terminated UTF-8 host name. Invalid input counts as a place to pay.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_money_host(host: *const c_char) -> i32 {
    if host.is_null() {
        return 1;
    }
    let host = unsafe { CStr::from_ptr(host) }.to_str();
    i32::from(host.map(privacy::money_host).unwrap_or(true))
}

/// # Safety
/// Pass a NUL-terminated UTF-8 window label. Invalid input is private.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_private_window(label: *const c_char) -> i32 {
    if label.is_null() {
        return 1;
    }
    let label = unsafe { CStr::from_ptr(label) }.to_str();
    i32::from(label.map(privacy::private_window).unwrap_or(true))
}

/// # Safety
/// Pass a NUL-terminated UTF-8 prompt. A missing or unreadable prompt opts out.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_declines_context(prompt: *const c_char) -> i32 {
    if prompt.is_null() {
        return 1;
    }
    let prompt = unsafe { CStr::from_ptr(prompt) }.to_str();
    i32::from(prompt.map(search::declines_context).unwrap_or(true))
}

fn result_string(result: Result<Value>) -> *mut c_char {
    let envelope = match result {
        Ok(v) => json!({"value":v}),
        Err(e) => json!({"error":e.to_string()}),
    };
    CString::new(envelope.to_string()).unwrap().into_raw()
}

/// # Safety
/// Both strings must remain NUL-terminated for this call. Free errors with recall_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_open(
    path: *const c_char,
    key: *const c_char,
    read_only: i32,
    error: *mut *mut c_char,
) -> *mut Engine {
    if path.is_null() || key.is_null() || error.is_null() {
        return std::ptr::null_mut();
    }
    let result = std::panic::catch_unwind(|| -> Result<_> {
        let path = unsafe { CStr::from_ptr(path) }.to_str()?;
        let key = unsafe { CStr::from_ptr(key) }.to_str()?;
        let db = store::open(Path::new(path), key, read_only != 0)?;
        let counters = if read_only == 2 {
            evaluation::writer(Path::new(path), key)
                .ok()
                .map(Mutex::new)
        } else {
            None
        };
        Ok(Engine {
            db: Mutex::new(db),
            counters,
        })
    })
    .unwrap_or_else(|_| Err("The local index could not start.".into()));
    match result {
        Ok(db) => Box::into_raw(Box::new(db)),
        Err(e) => {
            unsafe { *error = result_string(Err(e)) };
            std::ptr::null_mut()
        }
    }
}
/// # Safety
/// Use an open handle and a NUL-terminated UTF-8 request. Release the reply with recall_free.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_call(engine: *const Engine, request: *const c_char) -> *mut c_char {
    if engine.is_null() || request.is_null() {
        return result_string(Err("Missing local index.".into()));
    }
    let result = std::panic::catch_unwind(|| -> Result<_> {
        let request = unsafe { CStr::from_ptr(request) }.to_bytes();
        if request.len() > 1024 * 1024 {
            return Err("Request is too large.".into());
        }
        let engine = unsafe { &*engine };
        let body: Value = serde_json::from_slice(request)?;
        if let Some(op @ ("reviewRecord" | "agentSave")) = body["op"].as_str()
            && let Some(connection) = &engine.counters
        {
            let mut writer = connection
                .lock()
                .map_err(|_| "Review counters are unavailable.")?;
            let now = Utc::now().timestamp_millis();
            if op == "agentSave" {
                return collection::agent_save(&mut writer, &body, now);
            }
            return evaluation::record(&mut writer, &body, now, true);
        }
        // An earlier call that broke off left the lock marked, not the store: its change was undone as it ended.
        let mut db = engine.db.lock().unwrap_or_else(|held| {
            engine.db.clear_poison();
            held.into_inner()
        });
        if !db.is_autocommit() {
            db.execute_batch("ROLLBACK")?;
        }
        dispatch(&mut db, body)
    })
    .unwrap_or_else(|_| Err("The local query failed. Reopen Athren Recall.".into()));
    result_string(result)
}
/// # Safety
/// Pass each returned string at most once.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_free(ptr: *mut c_char) {
    if !ptr.is_null() {
        unsafe { drop(CString::from_raw(ptr)) }
    }
}
/// # Safety
/// Close exactly once after every active call has returned.
#[unsafe(no_mangle)]
pub unsafe extern "C" fn recall_close(ptr: *mut Engine) {
    if !ptr.is_null() {
        unsafe { drop(Box::from_raw(ptr)) }
    }
}

#[cfg(test)]
mod memory_eval;
#[cfg(test)]
mod stress;
#[cfg(test)]
mod tests;
