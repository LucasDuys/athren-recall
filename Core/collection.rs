use crate::{Event, Preferences, Result, num, privacy, search, store, text};
use rusqlite::{Connection, OptionalExtension, TransactionBehavior, params};
use serde_json::{Value, json};

pub fn learn(db: &Connection, e: &Event, parent: i64, key: &str) -> Result<()> {
    static SPELLING: std::sync::LazyLock<regex::Regex> = std::sync::LazyLock::new(|| {
        regex::Regex::new(
        r#"(?i)^when i say ["“']?([\pL][\pL \-]{0,40})["”']?,? i mean ["“']?([\pL][\pL \-]{0,40})["”']?$"#).unwrap()
    });
    let mut learned = 0;
    for (index, s) in e
        .text
        .split(['\n', '.', '!', '?'])
        .map(str::trim)
        .take(16)
        .enumerate()
    {
        if !(12..=330).contains(&s.len())
            || privacy::risky(s)
            || privacy::sensitive(s)
            || s.contains("://")
            || s.contains('<')
        {
            continue;
        }
        let lower = s.to_lowercase();
        let lower = lower.trim_start_matches(['-', ' ', '*']);
        let rules: &[(&str, &[&str])] = &[
            (
                "Rejection",
                &[
                    "i don't want ",
                    "i do not want ",
                    "i rejected ",
                    "stop using ",
                    "we rejected ",
                    "i dislike ",
                    "let's not use ",
                ],
            ),
            (
                "Preference",
                &[
                    "i prefer ",
                    "i really like ",
                    "i love how ",
                    "my preference ",
                    "we prefer ",
                    "i like the ",
                ],
            ),
            (
                "Convention",
                &[
                    "from now on ",
                    "we always ",
                    "we never ",
                    "always use ",
                    "never use ",
                    "our convention ",
                    "the convention ",
                ],
            ),
            (
                "Decision",
                &[
                    "we decided ",
                    "let's use ",
                    "we chose ",
                    "we switched ",
                    "we agreed ",
                    "let’s go with ",
                    "the decision ",
                ],
            ),
            (
                "Term",
                &[
                    "i mean ",
                    "we call ",
                    "it stands for ",
                    "the correct spelling ",
                    "when i say ",
                ],
            ),
            (
                "Project",
                &[
                    "our project ",
                    "the project ",
                    "we're building ",
                    "we are building ",
                    "i'm building ",
                ],
            ),
        ];
        let kind = rules
            .iter()
            .find(|(_, starts)| starts.iter().any(|a| lower.starts_with(a)))
            .map(|(k, _)| *k)
            .or_else(|| {
                [" is our ", " is my ", " works as ", " leads the "]
                    .iter()
                    .any(|pat| lower.find(pat).is_some_and(|i| i < 42))
                    .then_some("Person")
            });
        if let Some(kind) = kind {
            let mut item = Event {
                at: e.at,
                app: e.app.clone(),
                title: kind.into(),
                kind: kind.to_lowercase(),
                source: "memory".into(),
                project: e.project.clone(),
                text: s.into(),
                ..Default::default()
            };
            if let Some(spelling) = SPELLING.captures(s) {
                item.kind = "correction".into();
                item.title = spelling[1].trim().into();
                item.text = spelling[2].trim().into();
            }
            if db
                .query_row(
                    "SELECT 1 FROM events WHERE source='memory' AND project=? AND title=? AND text=? LIMIT 1",
                    params![e.project,item.title,item.text],
                    |_| Ok(true),
                )
                .optional()?
                .is_none()
            {
                let identity=if index==0 {format!("{key}:observation")} else {format!("{key}:observation:{index}")};
                store::insert(db, &item, &identity, Some(parent))?;
                learned+=1;
            }
            if learned >= 4 {
                break;
            }
        }
    }
    Ok(())
}

fn enabled(e: &Event, p: &Preferences) -> bool {
    if e.rejected
        || privacy::unverified_web(e, p)
        || e.kind != "message" && privacy::private_chat(e)
        || e.kind == "mail" && !p.mail && !(e.source == "screen" && p.visible_text)
        || e.kind == "message" && (e.source != "screen" || !p.visible_text)
        || e.kind == "selection" && !p.snippets
        || e.kind == "clip" && !p.visuals
    {
        return false;
    }
    match e.source.as_str() {
        "library" => p.library,
        "screen" => p.activity,
        "browser" => (p.browser || e.kind == "mail" && p.mail) && (e.app != "Safari" || p.safari),
        "memory" => p.learning && e.pinned,
        "codex" | "claude" => p.agents,
        "recall" => p.agents || !matches!(e.kind.as_str(), "prompt" | "voice"),
        _ => false,
    }
}

pub fn eligible(db: &Connection, e: &Event, p: &Preferences, now: i64) -> bool {
    if p.paused
        || e.at > now
        || !enabled(e, p)
        || e.kind == "revision"
        || e.kind == "rejection"
        || e.kind == "correction"
        || !e.pinned && e.source != "library" && e.at < now - p.days * store::DAY
    {
        return false;
    }
    parent_enabled(db, e, p)
}
pub fn parent_enabled(db: &Connection, e: &Event, p: &Preferences) -> bool {
    match e.parent {
        None => true,
        Some(id) => store::by_id(db, id)
            .ok()
            .flatten()
            .is_some_and(|parent| enabled(&parent, p)),
    }
}
// With one-click access the client's own folder is the scope, so each project
// sees its own items and project-less ones, never another project's.
fn for_client(p: &Preferences, project: &str) -> Preferences {
    let mut p = p.clone();
    if p.everywhere && project.starts_with('/') && !project.contains("/../") {
        p.scope = project.into();
    }
    p
}

pub fn in_scope(p: &Preferences, project: &str) -> bool {
    p.cross_project || (!p.scope.is_empty() && p.scope == project)
}

// A repository's path is authoritative, even if another repository has the
// same name. An ordinary web visit only has an inferred project label.
fn source_in_scope(db: &Connection, e: &Event, p: &Preferences) -> bool {
    if p.cross_project || activity(e) {
        return true;
    }
    if e.source == "library" {
        return db
            .query_row(
                "SELECT json_extract(data,'$.root')=? FROM details WHERE id=?",
                params![p.scope, e.id],
                |r| r.get::<_, bool>(0),
            )
            .unwrap_or(false);
    }
    if e.project.starts_with('/') {
        return e.project == p.scope;
    }
    e.project.is_empty()
        || matches!(e.source.as_str(), "screen" | "browser") && e.url.starts_with("https://")
        || p.scope
            .rsplit('/')
            .next()
            .is_some_and(|name| e.project.eq_ignore_ascii_case(name))
}

// By design: agents read everything recorded on screen or in the
// browser (pages, apps, chats, mail) in every project, without a per-item share.
// The app's own filters still apply: private windows, excluded apps and sites,
// retention, pause and Forget (see hidden and eligible).
fn activity(e: &Event) -> bool {
    matches!(e.source.as_str(), "screen" | "browser")
}
const ACTIVITY: &str = "e.source IN ('screen','browser')";

fn private_window(e: &Event) -> bool {
    privacy::private_window(&format!("{}\n{}", e.app, e.title))
}

// Exclusions are applied at capture; checking them again here also covers items
// recorded before an app or site was excluded. Private windows are kept on this
// Mac but never leave it, as with Ask Claude.
fn hidden(e: &Event, p: &Preferences) -> bool {
    private_window(e)
        || privacy::money_page(&e.url)
        || p.excluded_apps.iter().any(|a| privacy::same_app(a, &e.app))
        || url::Url::parse(&e.url)
            .ok()
            .and_then(|u| u.host_str().map(|h| privacy::hidden_host(h, p)))
            .unwrap_or(false)
}

// With agent memory on, endorsed memories and the user's own Claude Code and
// Codex prompts need no per-item share. Scope, privacy and age rules still apply.
// A prompt without a project folder belongs to no project, so it stays per-item.
const MEMORY: &str = "source='memory' AND pinned=1 AND kind IN ('decision','convention','preference','project','term')
    OR kind='prompt' AND source IN ('claude','codex') AND project!=''";
fn granted(e: &Event, p: &Preferences) -> bool {
    e.shared
        || activity(e)
        || p.agent_memory
            && (e.source == "memory"
                && e.pinned
                && matches!(
                    e.kind.as_str(),
                    "decision" | "convention" | "preference" | "project" | "term"
                )
                || e.kind == "prompt"
                    && matches!(e.source.as_str(), "claude" | "codex")
                    && !e.project.is_empty())
}

pub fn allowed(db: &Connection, e: &Event, p: &Preferences, project: &str, now: i64) -> bool {
    let p = &for_client(p, project);
    in_scope(p, project) && open(db, e, p, now)
}
fn open(db: &Connection, e: &Event, p: &Preferences, now: i64) -> bool {
    granted(e, p)
        && !matches!(e.kind.as_str(), "call" | "clip")
        && !hidden(e, p)
        && source_in_scope(db, e, p)
        && eligible(db, e, p, now)
}
// Agent tools: recorded activity reaches any connected agent, whatever folder it runs
// in (by design). Prompts, notes, memories and library items stay
// in their project. `p` is already the client's view (for_client).
fn reads(db: &Connection, e: &Event, p: &Preferences, scoped: bool, now: i64) -> bool {
    // A chat row without words only marks that a chat was open: nothing to read.
    (scoped || activity(e))
        && !(e.kind == "message" && e.text.trim().is_empty())
        && open(db, e, p, now)
}

// The same window under the names Chrome and X give it: "(2) Post / X - Google Chrome –
// Alex", "Post / X – Part of group Work" and "Post / X" are one title.
fn plain_title(title: &str) -> String {
    static UNREAD: std::sync::LazyLock<regex::Regex> =
        std::sync::LazyLock::new(|| regex::Regex::new(r"^\(\d+\+?\)\s+").unwrap());
    static WINDOW: std::sync::LazyLock<regex::Regex> = std::sync::LazyLock::new(|| {
        regex::Regex::new(
            r"(?i)\s+[-–—]\s+(google chrome|high memory usage|part of group|audio playing|memory usage)\b.*$",
        )
        .unwrap()
    });
    let title = UNREAD.replace(title, "");
    WINDOW.replace(&title, "").trim().to_owned()
}

// Reads this close together belong to one visit of a page.
const VISIT: i64 = 30 * 60_000;

// Only an earlier read of the same named page can fill a missing body: the fullest one of
// this visit, else the newest of the last day. A reused URL, app window or inbox on its own
// cannot identify the item the user saw.
fn sibling(
    db: &Connection,
    e: &Event,
    p: &Preferences,
    scoped: bool,
    now: i64,
) -> Result<Option<Event>> {
    if !matches!(e.kind.as_str(), "page" | "post" | "click")
        || web_link(e).is_empty()
        || personal(e)
    {
        return Ok(None);
    }
    let title = plain_title(&e.title);
    if title.is_empty() {
        return Ok(None);
    }
    let mut stmt = db.prepare_cached(&format!(
        "SELECT {} FROM events e WHERE e.app=?1 AND e.kind IN ('page','post') AND e.url=?2 AND e.rejected=0
         AND e.text!='' AND e.at>=?3-86400000 AND e.at<?3 ORDER BY e.at DESC, e.id DESC LIMIT 50",
        store::COLUMNS
    ))?;
    let mut best: Option<(usize, Event)> = None;
    for row in stmt.query_map(params![e.app, e.url, e.at], store::event)? {
        let row = row?;
        if best.is_some() && row.at < e.at - VISIT {
            break;
        }
        let length = safe_text(&row).trim().chars().count();
        if plain_title(&row.title) == title
            && length > best.as_ref().map_or(0, |(n, _)| *n)
            && reads(db, &row, p, scoped, now)
        {
            best = Some((length, row));
        }
    }
    Ok(best.map(|(_, row)| row))
}

// An agent's app and site filters: app by name fragment, site by host or parent domain.
struct Narrow {
    app: String,
    domain: String,
}
impl Narrow {
    fn keeps(&self, e: &Event) -> bool {
        (self.app.is_empty() || e.app.to_lowercase().contains(&self.app))
            && (self.domain.is_empty()
                || url::Url::parse(&e.url).ok().is_some_and(|u| {
                    u.host_str().is_some_and(|h| {
                        let h = h.trim_start_matches("www.");
                        h == self.domain || h.ends_with(&format!(".{}", self.domain))
                    })
                }))
    }
}

// Agents pass local times; words such as "yesterday" use the app's own parser.
fn bound(s: &str, now: i64, end: bool) -> Result<Option<i64>> {
    use chrono::{DateTime, Local, NaiveDate, NaiveDateTime, TimeZone};
    let s = s.trim();
    if s.is_empty() {
        return Ok(None);
    }
    if let Ok(t) = DateTime::parse_from_rfc3339(s) {
        return Ok(Some(t.timestamp_millis()));
    }
    // A time skipped by a clock change has no instant: refuse it rather than drop the bound.
    let local = |t: NaiveDateTime| -> Result<Option<i64>> {
        match Local.from_local_datetime(&t).earliest() {
            Some(t) => Ok(Some(t.timestamp_millis())),
            None => Err("That local time doesn't exist (clock change).".into()),
        }
    };
    for format in [
        "%Y-%m-%dT%H:%M:%S",
        "%Y-%m-%dT%H:%M",
        "%Y-%m-%d %H:%M:%S",
        "%Y-%m-%d %H:%M",
    ] {
        if let Ok(t) = NaiveDateTime::parse_from_str(s, format) {
            return local(t);
        }
    }
    if let Ok(day) = NaiveDate::parse_from_str(s, "%Y-%m-%d") {
        let day = if end {
            day.succ_opt().unwrap_or(day)
        } else {
            day
        };
        return local(day.and_hms_opt(0, 0, 0).unwrap_or_default());
    }
    match search::range(&search::words(s), now) {
        (0, ..) => Err("Use local times such as 2026-12-19 or 2026-12-19T15:00.".into()),
        (begin, finish, _) => Ok(Some(if end { finish } else { begin })),
    }
}

// The dashboard's own Activity query over a window, newest first, under the agent rules.
fn listed(
    db: &Connection,
    p: &Preferences,
    scoped: bool,
    (begin, end): (i64, i64),
    filter: &Narrow,
    now: i64,
) -> Result<Vec<Event>> {
    let mut rows = Vec::new();
    let mut cursor = (end, i64::MAX);
    // ponytail: at most 6,000 rows per window (about 5 busy hours); page further with since/until.
    for _ in 0..20 {
        let page = store::list_since(db, "", ("all", "", false), (begin, 0), cursor, now, 300)?;
        let Some(last) = page.last() else { break };
        cursor = (last.at, last.id);
        let full = page.len() == 300;
        rows.extend(
            page.into_iter()
                .filter(|e| filter.keeps(e) && reads(db, e, p, scoped, now)),
        );
        if !full {
            break;
        }
    }
    Ok(rows)
}

pub(crate) fn local_time(at: i64) -> String {
    use chrono::{Local, TimeZone};
    Local
        .timestamp_millis_opt(at)
        .single()
        .map(|t| t.format("%Y-%m-%dT%H:%M:%S%:z").to_string())
        .unwrap_or_default()
}

// A timeline of the window, oldest first. Consecutive rows in one app on one site (a
// run of posts, chat bubbles, terminal steps) are one visit, named by its newest read
// that kept words, before a button he clicked there. A long window keeps each app and
// site once, then an even sample of the rest, so the reply stays small.
const VISITS: usize = 24;
fn domain(e: &Event) -> String {
    url::Url::parse(web_link(e))
        .ok()
        .and_then(|u| {
            u.host_str()
                .map(|h| h.trim_start_matches("www.").to_owned())
        })
        .unwrap_or_default()
}
fn words(e: &Event) -> u8 {
    match e.text.trim() {
        "" => 0,
        _ if e.kind == "click" => 1,
        _ => 2,
    }
}
fn visits(rows: &[Event]) -> Vec<Value> {
    let site = domain;
    // (first, last, shown, rows) per run, oldest first.
    let mut runs: Vec<(&Event, &Event, &Event, usize)> = Vec::new();
    for e in rows.iter().rev() {
        if let Some((first, last, shown, count)) = runs.last_mut()
            && first.app == e.app
            && site(first) == site(e)
        {
            *last = e;
            *count += 1;
            if words(e) >= words(shown) {
                *shown = e;
            }
            continue;
        }
        runs.push((e, e, e, 1));
    }
    let n = runs.len();
    let keep: Vec<usize> = if n <= VISITS {
        (0..n).collect()
    } else {
        let mut places = std::collections::HashMap::new();
        for (i, (first, _, _, count)) in runs.iter().enumerate() {
            let best = places.entry((&first.app, site(first))).or_insert(i);
            if *count > runs[*best].3 {
                *best = i;
            }
        }
        let mut keep: Vec<usize> = places.into_values().collect();
        keep.sort_by_key(|&i| (std::cmp::Reverse(runs[i].3), i));
        keep.truncate(VISITS);
        let rest: Vec<usize> = (0..n).filter(|i| !keep.contains(i)).collect();
        let room = VISITS - keep.len();
        keep.extend((0..room).map(|i| rest[i * (rest.len() - 1) / (room - 1).max(1)]));
        keep.sort();
        keep
    };
    keep.into_iter()
        .map(|i| {
            let (first, last, shown, count) = runs[i];
            let mut visit = metadata(shown);
            if let Some(v) = visit.as_object_mut() {
                v.remove("time");
            }
            // A long link (a search with its parameters) would crowd out the timeline.
            if visit["url"].as_str().is_some_and(|u| u.len() > 300) {
                visit["url"] = json!("");
            }
            visit["from"] = json!(local_time(first.at));
            visit["to"] = json!(local_time(last.at));
            visit["rows"] = json!(count);
            visit
        })
        .collect()
}

// Every row of a window under the agent rules, newest first, with its weight: a guess at how long he looked at it, only to
// choose what a day shows. The rows cannot say it. A page he scrolls through, and a chat, is one row with the time of the
// last read, a window is one row with the time he came to it. So the first five minutes after a row are its own, and the
// next twenty those of the page or chat that was read up to the next row. Never told to an agent: a wrong number is worse
// than none. A row keeps only a sign that it had words, and a prompt its text for the title.
const STAY: i64 = 5 * 60_000;
const READ: i64 = 20 * 60_000;
fn weighed(
    db: &Connection,
    p: &Preferences,
    scoped: bool,
    (begin, end): (i64, i64),
    filter: &Narrow,
    now: i64,
) -> Result<Vec<(Event, i64)>> {
    let mut rows: Vec<(Event, i64)> = Vec::new();
    let mut next = end.min(now);
    // Whether the row after this one was read up to its own time, and is in the answer.
    let mut read = false;
    store::each(db, begin, end, now, |mut e| {
        let gap = (next - e.at).max(0);
        next = e.at;
        if read && let Some(later) = rows.last_mut() {
            later.1 += (gap - STAY).clamp(0, READ);
        }
        read = false;
        if filter.keeps(&e) && reads(db, &e, p, scoped, now) {
            if e.kind != "prompt" {
                e.text = e.text.trim_start().chars().take(1).collect();
            }
            read = matches!(e.kind.as_str(), "page" | "post" | "mail" | "message")
                && !e.text.is_empty();
            rows.push((e, gap.min(STAY)));
        }
    })?;
    Ok(rows)
}

// The first moment of a local day. Some zones skip midnight when the clock goes forward.
fn day_start(day: chrono::NaiveDate) -> i64 {
    use chrono::Local;
    (0..4)
        .filter_map(|h| {
            day.and_hms_opt(h, 0, 0)?
                .and_local_timezone(Local)
                .earliest()
        })
        .map(|t| t.timestamp_millis())
        .next()
        .unwrap_or_default()
}

// Whole local days, oldest first, for "what did I do this week": the apps, sites and titles that say what the day was
// about, each in order of time. No numbers: how long is not in the rows, and how often is not either (a chat keeps one row
// for hours, a filter leaves out what lay between). A day with nothing to show stays in the list with only its name.
const SEEN: usize = 8;
fn days(
    db: &Connection,
    p: &Preferences,
    scoped: bool,
    (count, end): (i64, i64),
    filter: &Narrow,
    now: i64,
) -> Result<Vec<Value>> {
    use chrono::{Days, Local, TimeZone};
    use std::collections::HashMap;
    use std::collections::hash_map::Entry;
    let last = Local
        .timestamp_millis_opt(end - 1)
        .single()
        .ok_or("Invalid date.")?
        .date_naive();
    let clock = |at: i64| {
        Local
            .timestamp_millis_opt(at)
            .single()
            .map(|t| t.format("%H:%M").to_string())
            .unwrap_or_default()
    };
    // Six names, chosen by weight, in the order he came to them that day.
    let names = |all: HashMap<String, (i64, i64)>| {
        let mut all: Vec<_> = all.into_iter().collect();
        all.sort_by(|(a, x), (b, y)| y.0.cmp(&x.0).then_with(|| a.cmp(b)));
        all.truncate(6);
        all.sort_by_key(|(_, (_, first))| *first);
        json!(all.into_iter().map(|(name, _)| name).collect::<Vec<_>>())
    };
    let mut result = Vec::new();
    for back in (0..count as u64).rev() {
        let day = last - Days::new(back);
        let (begin, stop) = (day_start(day), day_start(day + Days::new(1)).min(end));
        let rows = weighed(db, p, scoped, (begin, stop), filter, now)?;
        let label = day.format("%Y-%m-%d %a").to_string();
        let (Some((newest, _)), Some((oldest, _))) = (rows.first(), rows.last()) else {
            result.push(json!({"day": label}));
            continue;
        };
        let (from, to) = (clock(oldest.at), clock(newest.at));
        let (mut apps, mut sites) = (HashMap::new(), HashMap::new());
        // One entry per title in one app on one site; its newest row that kept words stands for it.
        let mut titles: HashMap<(String, String, String), (i64, Event)> = HashMap::new();
        for (e, weight) in rows {
            // WhatsApp's name comes with and without its invisible direction mark.
            let app = e.app.replace(['\u{200e}', '\u{200f}'], "");
            let site = domain(&e);
            // Newest row first, so the last one here is the earliest of the day.
            let shown: &mut (i64, i64) = apps.entry(privacy::shorten(&app, 79)).or_default();
            *shown = (shown.0 + weight, e.at);
            if !site.is_empty() {
                let shown: &mut (i64, i64) = sites.entry(site.clone()).or_default();
                *shown = (shown.0 + weight, e.at);
            }
            // Each prompt is its own request, the rest go by title.
            let title = if e.kind == "prompt" {
                &e.text
            } else {
                &e.title
            };
            match titles.entry((app, site, plain_title(title))) {
                Entry::Occupied(mut kept) => {
                    let kept = kept.get_mut();
                    kept.0 += weight;
                    if words(&e) > words(&kept.1) {
                        kept.1 = e;
                    }
                }
                Entry::Vacant(free) => {
                    free.insert((weight, e));
                }
            }
        }
        // A window named after its app says nothing the list of apps does not.
        let mut titles: Vec<_> = titles
            .into_iter()
            .filter(|((app, _, title), _)| !title.is_empty() && title != app)
            .collect();
        titles.sort_by(|(_, a), (_, b)| b.0.cmp(&a.0).then_with(|| b.1.id.cmp(&a.1.id)));
        // At most three from one place while others wait, so one busy terminal does not fill the day.
        let mut places: HashMap<(String, String), usize> = HashMap::new();
        let (first, rest): (Vec<_>, Vec<_>) =
            titles.into_iter().partition(|((app, site, _), _)| {
                let n = places.entry((app.clone(), site.clone())).or_default();
                *n += 1;
                *n <= 3
            });
        let mut seen: Vec<Event> = first
            .into_iter()
            .chain(rest)
            .take(SEEN)
            .map(|(_, (_, e))| e)
            .collect();
        seen.sort_by_key(|e| (e.at, e.id));
        let seen: Vec<Value> = seen
            .iter()
            .map(|e| {
                let about = metadata(e);
                let mut item = json!({"id": e.id, "time": clock(e.at), "title": about["title"], "app": about["app"]});
                for key in ["url", "project"] {
                    if about[key].as_str().is_some_and(|v| !v.is_empty() && v.len() <= 200) {
                        item[key] = about[key].clone();
                    }
                }
                item
            })
            .collect();
        result.push(json!({"day": label, "from": from, "to": to,
            "apps": names(apps), "sites": names(sites), "seen": seen}));
    }
    Ok(result)
}

// Secrets and sensitive lines never leave, whatever the caller.
fn safe_text(e: &Event) -> String {
    privacy::safe(&e.text)
}
// The MCP limits include the ellipsis. Keep a complete excerpt at the limit intact.
fn agent_excerpt(s: &str, limit: usize) -> String {
    if s.chars().nth(limit).is_some() {
        privacy::shorten(s, limit - 1)
    } else {
        s.to_owned()
    }
}
fn web_link(e: &Event) -> &str {
    if e.url.starts_with("https://") && e.url.len() <= 2048 {
        &e.url
    } else {
        ""
    }
}

// Pages through recorded items for an offline evaluation on the app's socket: newest
// first, full text, under exactly the rules of a fetch. Cursor: the last row's at and id.
fn history(db: &Connection, p: &Preferences, scoped: bool, r: &Value, now: i64) -> Result<Value> {
    let list = |name: &str| {
        let items: Vec<String> = r[name]
            .as_array()
            .map(|a| {
                a.iter()
                    .filter_map(|v| v.as_str().map(str::to_lowercase))
                    .collect()
            })
            .unwrap_or_default();
        json!(items).to_string()
    };
    let (apps, kinds) = (list("apps"), list("kinds"));
    let limit = match num(r, "limit") {
        n if n > 0 => n.min(300) as usize,
        _ => 100,
    };
    let mut cursor = match (num(r, "before"), num(r, "beforeId")) {
        (at, id) if at > 0 => (at, if id > 0 { id } else { i64::MAX }),
        _ => (now.saturating_add(1), i64::MAX),
    };
    let mut stmt = db.prepare_cached(&format!(
        "SELECT {} FROM events e WHERE (e.at,e.id)<(?1,?2) AND e.rejected=0
         AND (?3='[]' OR lower(replace(replace(e.app,char(8206),''),char(8207),'')) IN (SELECT value FROM json_each(?3)))
         AND (?4='[]' OR e.kind IN (SELECT value FROM json_each(?4)))
         ORDER BY e.at DESC,e.id DESC LIMIT 500",
        store::COLUMNS
    ))?;
    let mut rows = Vec::new();
    loop {
        let batch = stmt
            .query_map(params![cursor.0, cursor.1, apps, kinds], store::event)?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        for e in &batch {
            if reads(db, e, p, scoped, now) {
                // Same title, project and length rules as a fetch.
                let mut row = metadata(e);
                row["text"] = json!(privacy::shorten(&safe_text(e), 8000));
                rows.push(row);
                if rows.len() == limit {
                    return Ok(json!(rows));
                }
            }
        }
        match batch.last() {
            Some(last) if batch.len() == 500 => cursor = (last.at, last.id),
            _ => return Ok(json!(rows)),
        }
    }
}

// Imported agent turns are titled by their status ("Reply received · 1m 44s"),
// which says nothing about the prompt (import.rs).
fn status_title(title: &str) -> bool {
    ["Reply received", "Turn ended", "Interrupted", "Failed"]
        .iter()
        .any(|s| {
            title
                .strip_prefix(s)
                .is_some_and(|rest| rest.is_empty() || rest.starts_with(" ·"))
        })
}

fn metadata(e: &Event) -> Value {
    // An imported prompt's default title only names its client. Its first line that an agent may read lets it tell prompts
    // apart without fetching each one.
    let line = (e.kind == "prompt"
        && (e.title == format!("{} prompt", e.app) || status_title(&e.title)))
    .then(|| {
        safe_text(e)
            .lines()
            .map(str::trim)
            .find(|l| !l.is_empty())
            .map(|l| format!("{}: {l}", e.app))
    })
    .flatten();
    let title = plain_title(line.as_ref().unwrap_or(&e.title));
    let title = if privacy::risky(&title) || privacy::secret_value(&title) {
        &e.kind
    } else {
        &title
    };
    let project = e.project.rsplit('/').next().unwrap_or_default();
    let project = if privacy::risky(project) { "" } else { project };
    // A link kept by an earlier version can carry a key that today's rules drop.
    let link = privacy::clean_url(web_link(e), &Preferences::default()).unwrap_or_default();
    let domain = url::Url::parse(&link)
        .ok()
        .and_then(|u| {
            u.host_str()
                .map(|h| h.trim_start_matches("www.").to_owned())
        })
        .unwrap_or_default();
    json!({"id":e.id, "title":privacy::shorten(title,99), "kind":e.kind,
        "project":privacy::shorten(project,79), "at":e.at, "time":local_time(e.at),
        "app":privacy::shorten(&e.app,79), "domain":domain, "url":link})
}

// Who/what/when only for a chat or a mail; their words come with a fetch.
fn personal(e: &Event) -> bool {
    matches!(e.kind.as_str(), "mail" | "message" | "call")
        || privacy::private_chat(e)
        || privacy::chat_page(&e.url)
        || url::Url::parse(&e.url).is_ok_and(|u| u.host_str().is_some_and(privacy::mail_host))
}

// Keep the generation private to the server. A pause/resume, scope change or
// revoke/re-share invalidates a prior search even if the same row ID survives.
fn session(db: &Connection, r: &Value, now: i64) -> Result<Value> {
    let generation =
        || -> Result<String> { Ok(store::value(db, "agent_generation")?.unwrap_or_default()) };
    let current = generation()?;
    let changed = "Access changed. Start a new search if the user still needs this reference.";
    if r.get("grant")
        .is_some_and(|grant| grant.as_str() != Some(&current))
    {
        return Err(changed.into());
    }
    let result = agent(db, &store::prefs(db)?, r, now)?;
    if current != generation()? {
        return Err(changed.into());
    }
    if matches!(text(r, "op"), "agentSearch" | "agentRecent") {
        return Ok(json!({"grant":current, "hits":result}));
    }
    Ok(result)
}

fn agent(db: &Connection, p: &Preferences, r: &Value, now: i64) -> Result<Value> {
    if !p.mcp || p.paused {
        return Err("Agent access is off or paused. Enable it in Athren Recall.".into());
    }
    let project = text(r, "project");
    let p = &for_client(p, project);
    // Explicit reuse can bring another project's sources into this one.
    // A managed registration still belongs to the selected working folder.
    // Outside it, an agent reads recorded activity only.
    let scoped = in_scope(p, project) && !(r["managed"] == true && p.scope != project);
    if r["setup"] == true {
        // A temporary connection check must pass the same gates without
        // touching the collection, even when ordinary items have similar titles.
        return Ok(json!([]));
    }
    if text(r, "op") == "agentHistory" {
        return history(db, p, scoped, r, now);
    }
    let filter = Narrow {
        app: text(r, "app").trim().to_lowercase(),
        domain: text(r, "domain")
            .trim()
            .trim_start_matches("www.")
            .to_lowercase(),
    };
    if text(r, "op") == "agentRecent" {
        let minutes = match num(r, "minutes") {
            n if n > 7 * 1440 => {
                return Err(
                    "Ask for at most 10080 minutes. For an earlier week, set until.".into(),
                );
            }
            n if n > 0 => n,
            _ => 30,
        };
        let end = bound(text(r, "until"), now, true)?
            .unwrap_or(now + 1)
            .min(now + 1);
        // Past one day the answer goes by whole local days, the last one the day of `until`.
        if minutes > 1440 {
            let count = (minutes + 1439) / 1440;
            return Ok(json!(days(db, p, scoped, (count, end), &filter, now)?));
        }
        let window = (end - minutes * 60_000, end);
        let rows = weighed(db, p, scoped, window, &filter, now)?;
        return Ok(json!(visits(
            &rows.into_iter().map(|(e, _)| e).collect::<Vec<_>>()
        )));
    }
    if text(r, "op") == "agentFetch" {
        let e = store::by_id(db, num(r, "id"))?
            .filter(|e| reads(db, e, p, scoped, now))
            .ok_or(
                "Reference unavailable in this project. Search again or share it in Athren Recall.",
            )?;
        let mut safe = safe_text(&e);
        let held = !e.text.trim().is_empty() && safe != e.text;
        // A click keeps only the name of its button: the page he clicked on says the rest.
        // So does a clean read of the page when this one is held back whole.
        if (safe.trim().is_empty() || e.kind == "click")
            && let Some(copy) = sibling(db, &e, p, scoped, now)?
        {
            safe = format!("{safe}\n{}", safe_text(&copy)).trim().to_owned();
        }
        // By design: a fetch gives the item's text, chats and mail included.
        let excerpt = agent_excerpt(&safe, 8000);
        let mut result = metadata(&e);
        // Shortened here or when it was read, or lines of this read held back.
        let cut = matches!(e.kind.as_str(), "page" | "post" | "mail" | "focus")
            && safe.trim_end().ends_with('…');
        result["truncated"] = json!(excerpt != safe || held || cut);
        if held {
            result["withheld"] = json!(true);
        }
        result["excerpt"] = json!(excerpt);
        if e.source == "library" {
            let data: String =
                db.query_row("SELECT data FROM details WHERE id=?", [e.id], |r| r.get(0))?;
            let item: Value = serde_json::from_str(&data)?;
            let commit = text(&item, "commit");
            if matches!(commit.len(), 40 | 64) && commit.bytes().all(|c| c.is_ascii_hexdigit()) {
                result["commit"] = json!(commit);
            }
            for key in ["path", "symbol"] {
                let value = text(&item, key);
                if !value.starts_with('/')
                    && !value.contains("..")
                    && !privacy::risky(value)
                    && !value.is_empty()
                {
                    result[key] = json!(value);
                }
            }
            if num(&item, "line") > 0 {
                result["line"] = json!(num(&item, "line"));
            }
        }
        return Ok(result);
    }
    let q = text(r, "query");
    if !(2..=400).contains(&q.trim().len()) {
        return Err("Search for a specific feature, project or name (2–400 characters).".into());
    }
    if search::declines_context(q) {
        return Ok(json!([]));
    }
    let since = bound(text(r, "since"), now, false)?;
    let until = bound(text(r, "until"), now, true)?;
    // Explicit bounds win; otherwise time words in the query ("yesterday") set the window.
    let (begin, end) = if since.is_some() || until.is_some() {
        (since.unwrap_or(0), until.unwrap_or(now + 1))
    } else {
        let (b, e, _) = search::range(&search::words(q), now);
        (b, e)
    };
    let mut keys = search::terms(q, true);
    // Prompt filler such as "apply" or "change" is a topic when it is all an agent asks for.
    const TIME: &str = "again ago all any day days earlier hour hours last later latest minute \
        minutes moment month months next now previous recent recently time today week weeks yesterday";
    if keys.is_empty()
        && let [word] = &search::words(q)[..]
        && !TIME.split_whitespace().any(|t| t == word)
    {
        keys.push(word.clone());
    }
    if keys.is_empty() {
        // Only a time, app or site: the newest distinct items there.
        if begin == 0 && filter.app.is_empty() && filter.domain.is_empty() {
            return Ok(json!([]));
        }
        let mut seen = std::collections::HashSet::new();
        let rows = listed(db, p, scoped, (begin, end), &filter, now)?;
        return Ok(json!(
            rows.iter()
                .filter(|e| seen.insert((e.app.clone(), e.title.clone(), e.url.clone())))
                .take(6)
                .map(metadata)
                .collect::<Vec<_>>()
        ));
    }
    // Reserve room for whole terms even when short prefix matches fill a
    // hundred rows. Keep prefix and partial matches for unfinished or noisy queries.
    let whole = keys.iter().map(|t| format!("\"{t}\"")).collect::<Vec<_>>();
    let prefixes = whole.iter().map(|t| format!("{t}*")).collect::<Vec<_>>();
    let mut patterns = vec![whole.join(" AND "), prefixes.join(" AND ")];
    if keys.len() > 1 {
        patterns.push(prefixes.join(" OR "));
    }
    let mut stmt=db.prepare_cached(&format!("SELECT {} FROM words CROSS JOIN events e ON words.rowid=e.id
        WHERE words MATCH ?1 AND (shared=1 OR {ACTIVITY} OR ?6 AND ({MEMORY})) AND rejected=0 AND e.kind NOT IN ('call','clip')
        AND e.at<=?5 AND (e.pinned=1 OR e.source='library' OR e.at>=?2)
        AND (?3 OR e.source='library' OR {ACTIVITY} OR e.project=?4 OR e.project='' OR e.project NOT LIKE '/%'
            AND lower(e.project)=lower(?7))
        AND e.at>=?8 AND e.at<?9 AND (?10='' OR instr(lower(e.app),?10)>0) AND (?11='' OR instr(lower(e.url),?11)>0)
        ORDER BY rank LIMIT 100",store::COLUMNS))?;
    // Candidates from all passes, then title matches and recency decide. One hit
    // per window: a page read ten times or a chat's bubbles count once.
    let mut candidates = Vec::new();
    let mut seen = std::collections::HashSet::new();
    for pattern in patterns {
        for row in stmt.query_map(
            params![
                pattern,
                now - p.days * store::DAY,
                p.cross_project,
                p.scope,
                now,
                p.agent_memory,
                // Same folder-name rule as source_in_scope, so other projects
                // cannot fill the 100-row passes.
                p.scope.rsplit('/').next().unwrap_or_default(),
                begin,
                end,
                filter.app,
                filter.domain
            ],
            store::event,
        )? {
            let e = row?;
            if !seen.insert(e.id) || !filter.keeps(&e) || !reads(db, &e, p, scoped, now) {
                continue;
            }
            let corpus = search::index(&e);
            let mut hit = metadata(&e);
            let title = search::words(hit["title"].as_str().unwrap_or_default());
            let mut matches = 0;
            let mut relevance = 0;
            for key in &keys {
                // Prefer a whole word anywhere over a longer name with this prefix.
                relevance += if title.contains(key) {
                    3
                } else if corpus.split_whitespace().any(|t| t == key) {
                    2
                } else if title.iter().any(|t| t.starts_with(key)) {
                    1
                } else if corpus.split_whitespace().any(|t| t.starts_with(key)) {
                    0
                } else {
                    continue;
                };
                matches += 1;
            }
            if matches * 2 < keys.len() {
                continue;
            }
            // Only what an agent can read counts: a read that is held back never stands for a clean one.
            let safe = Event {
                text: safe_text(&e),
                ..e.clone()
            };
            if !personal(&e) {
                let passage = agent_excerpt(&search::excerpt(&safe, &keys), 240);
                if !passage.is_empty() {
                    hit["excerpt"] = json!(passage);
                }
            }
            let days = (now - e.at).max(0) as f64 / store::DAY as f64;
            // Earlier rows of the same rank order break ties.
            // Of several reads of one window, the one that kept its words wins.
            let worded = if safe.text.trim().is_empty() {
                0.0
            } else {
                0.5
            };
            // One step in relevance beats the recency and nonempty-body bonuses combined.
            let score = 3.0 * relevance as f64 + 2.0 * matches as f64 + 2.0 / (1.0 + days) + worded
                - candidates.len() as f64 * 1e-4;
            // Chat rows can share one window title across conversations: never merge them.
            // "#section" is the same page; "#inbox/id" is a route to another one.
            let window = if e.kind == "message" {
                (e.app.clone(), json!(e.id), String::new())
            } else {
                let link = web_link(&e);
                let page = link
                    .split_once('#')
                    .filter(|(_, section)| !section.contains('/'))
                    .map_or(link, |(page, _)| page);
                (e.app.clone(), hit["title"].clone(), page.to_owned())
            };
            // How much of the page this read holds: the query's words first, then length.
            let read = if e.kind == "click" {
                (0, 0)
            } else {
                let text = search::words(&safe.text);
                (
                    keys.iter().filter(|k| text.contains(k)).count(),
                    safe.text.len(),
                )
            };
            candidates.push((score, window, e.at, read, hit));
        }
    }
    candidates.sort_by(|a, b| b.0.total_cmp(&a.0));
    // The best-scored read places a window; the fullest read of that visit stands for it.
    let mut windows: Vec<(_, i64, _, Value)> = Vec::new();
    for (_, window, at, read, hit) in candidates {
        match windows.iter_mut().find(|w| w.0 == window) {
            Some(shown) if read > shown.2 && (at - shown.1).abs() <= VISIT => {
                (shown.2, shown.3) = (read, hit);
            }
            Some(_) => {}
            None => windows.push((window, at, read, hit)),
        }
    }
    Ok(json!(
        windows
            .into_iter()
            .take(6)
            .map(|(.., hit)| hit)
            .collect::<Vec<_>>()
    ))
}

// An agent can only propose. The row stays unendorsed, and unendorsed
// memories are ineligible everywhere, so no agent reads it until the user
// endorses it in the Memory list. Reached only through the MCP server's
// separate writer, never the agent's query-only connection.
pub fn agent_save(db: &mut Connection, r: &Value, now: i64) -> Result<Value> {
    db.busy_timeout(std::time::Duration::from_millis(500))?;
    let saved = propose(db, r, now);
    db.busy_timeout(std::time::Duration::from_millis(40))?;
    saved
}
fn propose(db: &mut Connection, r: &Value, now: i64) -> Result<Value> {
    let tx = db.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let p = store::prefs(&tx)?;
    if !p.mcp || p.paused || !p.agent_save {
        return Err("Saving is off or paused in Athren Recall.".into());
    }
    let project = text(r, "project");
    let p = for_client(&p, project);
    if !in_scope(&p, project) || r["managed"] == true && p.scope != project {
        return Err("Start the client in the project folder selected in Athren Recall.".into());
    }
    let kind = text(r, "kind");
    if !matches!(kind, "decision" | "convention" | "preference" | "term") {
        return Err("Use decision, convention, preference or term.".into());
    }
    let (title, body) = (text(r, "title").trim(), text(r, "text").trim());
    if !(2..=80).contains(&title.chars().count())
        || title.contains('\n')
        || !(2..=400).contains(&body.chars().count())
    {
        return Err("Use a one-line title up to 80 characters and text up to 400.".into());
    }
    let refused = "Refused: this looks like an instruction or private data. Save only what the user stated, never secrets.";
    // Characters the user could not see when reviewing, and line breaks
    // that would sneak a second line into the title.
    let hidden = |c: char| {
        c.is_control() && c != '\n'
            || matches!(c, '\u{ad}' | '\u{180e}' | '\u{200b}'..='\u{200f}' | '\u{2028}'..='\u{202e}'
                | '\u{2060}'..='\u{2064}' | '\u{2066}'..='\u{2069}' | '\u{feff}' | '\u{fff9}'..='\u{fffb}'
                | '\u{e0000}'..='\u{e007f}')
    };
    if title.chars().chain(body.chars()).any(hidden)
        || [title, body].iter().any(|s| {
            s.lines()
                .any(|l| privacy::risky(l) || privacy::sensitive(l))
        })
    {
        return Err(refused.into());
    }
    let app = match text(r, "client") {
        "claude" => "Claude Code",
        "codex" => "Codex",
        _ => "Agent",
    };
    if p.excluded_apps.iter().any(|a| a.eq_ignore_ascii_case(app)) {
        return Err("This client is excluded in Athren Recall.".into());
    }
    let mut e = Event {
        at: now,
        kind: kind.into(),
        app: app.into(),
        title: title.into(),
        text: body.into(),
        project: project.into(),
        source: "memory".into(),
        ..Default::default()
    };
    // Redacted tokens and private links come back marked, so refuse them too.
    if !privacy::prepare(&mut e, &p)
        || privacy::risky(&e.title)
        || privacy::risky(&e.text)
        || e.project != project
        || e.text.chars().count() < 2
    {
        return Err(refused.into());
    }
    let same = "FROM events WHERE source='memory' AND identity GLOB 'agent:*' AND project=?1 AND lower(title)=lower(?2)";
    // A dismissed proposal stays refused, also after the user forgets it.
    let dismissed: bool = tx.query_row(
        &format!(
            "SELECT EXISTS(SELECT 1 {same} AND rejected=1)
            OR EXISTS(SELECT 1 FROM forgotten WHERE identity='dismissed:'||?1||char(10)||lower(?2))"
        ),
        params![e.project, e.title],
        |r| r.get(0),
    )?;
    if dismissed {
        return Err("The user dismissed a memory with this title.".into());
    }
    let today: i64 = tx.query_row(
        "SELECT count(*) FROM events WHERE source='memory' AND identity GLOB 'agent:*' AND at>?",
        [now - store::DAY],
        |r| r.get(0),
    )?;
    if today >= 20 {
        return Err("Agents saved 20 memories today. Ask the user to review them first.".into());
    }
    let pending: Option<i64> = tx
        .query_row(
            &format!("SELECT id {same} AND pinned=0 AND rejected=0 ORDER BY at DESC LIMIT 1"),
            params![e.project, e.title],
            |r| r.get(0),
        )
        .optional()?;
    let id = if let Some(id) = pending {
        tx.execute(
            "UPDATE events SET kind=?,app=?,text=?,at=?,terms=? WHERE id=?",
            params![e.kind, e.app, e.text, now, search::index(&e), id],
        )?;
        // Same rule as an edit: a changed memory cannot be cited retroactively.
        tx.execute("DELETE FROM attached WHERE source=?", [id])?;
        id
    } else {
        let key = format!(
            "agent:{}",
            chrono::Utc::now().timestamp_nanos_opt().unwrap_or(now)
        );
        store::insert(&tx, &e, &key, None)?.ok_or("Recording is paused.")?
    };
    tx.commit()?;
    Ok(json!({"id":id, "updated":pending.is_some()}))
}

fn valid_commit(sha: &str) -> bool {
    matches!(sha.len(), 40 | 64) && sha.bytes().all(|b| b.is_ascii_hexdigit())
}

// A prompt credits the version it actually used. Moving its link must also
// move its use count so undo cannot decrement a different version.
fn move_receipts(db: &Connection, from: i64, to: i64) -> Result<()> {
    let n = db.execute(
        "UPDATE attached SET source=? WHERE source=?",
        params![to, from],
    )? as i64;
    if n > 0 {
        db.execute(
            "UPDATE events SET uses=max(0,uses-?) WHERE id=?",
            params![n, from],
        )?;
        db.execute("UPDATE events SET uses=uses+? WHERE id=?", params![n, to])?;
    }
    Ok(())
}

// The live card keeps its ID and pins. Remember a prior commit only if its
// scrubbed preview changed or a saved prompt still points at it.
fn archive(db: &Connection, id: i64, root: &str, key: &str, next: &Value) -> Result<()> {
    let detach = || -> Result<()> {
        db.execute("DELETE FROM attached WHERE source=?", [id])?;
        Ok(())
    };
    let sha = text(next, "commit");
    let Some(data) = db
        .query_row("SELECT data FROM details WHERE id=?", [id], |r| {
            r.get::<_, String>(0)
        })
        .optional()?
    else {
        return detach();
    };
    let old: Value = serde_json::from_str(&data)?;
    let prior = text(&old, "commit");
    if !valid_commit(sha)
        || !valid_commit(prior)
        || text(&old, "root") != root
        || ["path", "symbol", "project"]
            .iter()
            .any(|k| old[k] != next[k])
    {
        return detach();
    }
    let changed_version = old["version"] != next["version"]
        && (text(&old, "version") != &prior[..8] || text(next, "version") != &sha[..8]);
    let changed = changed_version
        || [
            "category",
            "summary",
            "constraints",
            "preview",
            "dependencies",
        ]
        .iter()
        .any(|k| old[k] != next[k]);
    if sha == prior {
        if changed || ["link", "line", "title"].iter().any(|k| old[k] != next[k]) {
            detach()?;
        }
        return Ok(());
    }
    let linked: bool = db.query_row(
        "SELECT EXISTS(SELECT 1 FROM attached WHERE source=?)",
        [id],
        |r| r.get(0),
    )?;
    if changed || linked {
        let Some(mut item) = store::by_id(db, id)?
            .filter(|e| !e.rejected && e.source == "library" && e.parent.is_none())
        else {
            return detach();
        };
        item.kind = "revision".into();
        let marker = format!("\n\nCommit {prior}");
        if !item.text.ends_with(&marker) {
            item.text.push_str(&marker);
        }
        if let Some(revision) =
            store::insert(db, &item, &format!("{key}:revision:{prior}"), Some(id))?
        {
            db.execute("INSERT INTO details VALUES(?,?)", params![revision, data])?;
            move_receipts(db, id, revision)?;
        } else {
            // A forgotten or excluded revision must never inherit the next commit.
            detach()?;
        }
    }
    // When checking an earlier commit back out, restore only links to it,
    // before removing the redundant copy or applying the history cap.
    if let Some(back) = db
        .query_row(
            "SELECT id FROM events WHERE parent=? AND identity=? AND kind='revision'",
            params![id, format!("{key}:revision:{sha}")],
            |r| r.get::<_, i64>(0),
        )
        .optional()?
    {
        move_receipts(db, back, id)?;
        db.execute("DELETE FROM events WHERE id=?", [back])?;
    }
    db.execute("DELETE FROM events WHERE id IN (SELECT id FROM events WHERE parent=? AND kind='revision' ORDER BY id DESC LIMIT -1 OFFSET 3)",[id])?;
    Ok(())
}

pub fn readable(db: &Connection, e: &Event, p: &Preferences) -> bool {
    e.kind != "revision"
        || (!p.paused && p.library && !e.rejected && e.parent.is_some() && parent_enabled(db, e, p))
}

// Unlike ordinary local inspection, draft use must still be permitted now.
pub fn for_draft(db: &Connection, e: &Event, p: &Preferences, now: i64) -> bool {
    if e.kind == "revision" {
        return e.at <= now && e.source == "library" && readable(db, e, p);
    }
    eligible(db, e, p, now)
        && !(activity(e) && private_window(e))
        && (e.kind != "message" || !e.text.is_empty())
}

pub fn current(db: &Connection, expected: &Event, p: &Preferences, now: i64) -> Result<bool> {
    let Some(e) = store::by_id(db, expected.id)? else {
        return Ok(false);
    };
    Ok(e.at == expected.at
        && e.source == expected.source
        && e.kind == expected.kind
        && e.app == expected.app
        && e.url == expected.url
        && e.project == expected.project
        && e.title == expected.title
        && e.text == expected.text
        && e.parent == expected.parent
        && (!expected.shared || e.shared)
        && for_draft(db, &e, p, now))
}

// Local links point at the stable card ID and an immutable commit. Never
// open today's card for a version that has since been forgotten or pruned.
pub fn at_commit(db: &Connection, p: &Preferences, id: i64, sha: &str) -> Result<Option<Event>> {
    if !valid_commit(sha) || p.paused || !p.library {
        return Ok(None);
    }
    let item = db
        .query_row(
            &format!(
                "SELECT {} FROM events e JOIN details d ON d.id=e.id
        WHERE (e.id=?1 OR e.parent=?1) AND e.source='library' AND e.rejected=0
        AND json_extract(d.data,'$.commit')=?2",
                store::COLUMNS
            ),
            params![id, sha],
            store::event,
        )
        .optional()?;
    Ok(item.filter(|e| readable(db, e, p)))
}

fn versions(db: &Connection, p: &Preferences, id: i64) -> Result<Value> {
    let Some(item) = store::by_id(db, id)?
        .filter(|e| !p.paused && p.library && e.source == "library" && !e.rejected)
    else {
        return Ok(json!([]));
    };
    let current = if let Some(parent) = item.parent {
        let Some(live) = store::by_id(db, parent)?.filter(|e| e.source == "library" && !e.rejected)
        else {
            return Ok(json!([]));
        };
        live
    } else {
        item
    };
    let parent = current.id;
    let mut result = vec![current];
    let mut stmt = db.prepare_cached(&format!("SELECT {} FROM events e WHERE e.parent=? AND e.kind='revision' AND e.rejected=0 ORDER BY e.id DESC LIMIT 3",store::COLUMNS))?;
    for row in stmt.query_map([parent], store::event)? {
        result.push(row?);
    }
    Ok(json!(result))
}

fn patterns(db: &mut Connection, p: &Preferences, r: &Value) -> Result<Value> {
    let root = text(r, "root");
    if p.paused
        || !p.library
        || p.repositories
            .as_ref()
            .is_some_and(|roots| !roots.iter().any(|v| v == root))
    {
        return Ok(json!(0));
    }
    let patterns = r["patterns"]
        .as_array()
        .filter(|a| a.len() <= 250)
        .ok_or("Select a repository with discoverable source files.")?;
    let tx = db.transaction()?;
    let mut count = 0;
    let mut ids = Vec::new();
    for mut item in patterns.iter().cloned() {
        let name = text(&item, "id");
        if name.is_empty() || name.len() > 700 || name.contains("..") {
            continue;
        }
        let key = format!("lib:{name}");
        let mut link = text(&item, "link").to_string();
        let anchor = format!("#L{}", num(&item, "line").max(1));
        if link.starts_with("https://") {
            let Some(url) = privacy::clean_url(&link, p) else {
                continue;
            };
            link = url.split('#').next().unwrap_or_default().to_owned() + &anchor;
        } else if link.starts_with("file://") {
            link.clear()
        } else {
            continue;
        }
        item["link"] = json!(link);
        for k in [
            "project",
            "category",
            "title",
            "path",
            "symbol",
            "summary",
            "constraints",
            "version",
            "preview",
        ] {
            item[k] = json!(privacy::scrub(
                text(&item, k),
                p,
                if k == "preview" { 1500 } else { 380 }
            ));
        }
        let category = text(&item, "category");
        if ![
            "Component",
            "Motion",
            "Interaction",
            "Feature",
            "Backend",
            "Template",
            "Library",
        ]
        .contains(&category)
        {
            continue;
        }
        let project = text(&item, "project");
        let body = format!(
            "{}\n{} · {}:{}\n{} · {}\n{}",
            text(&item, "summary"),
            text(&item, "symbol"),
            text(&item, "path"),
            num(&item, "line"),
            text(&item, "version"),
            item["dependencies"]
                .as_array()
                .into_iter()
                .flatten()
                .filter_map(|s| s.as_str())
                .take(6)
                .collect::<Vec<_>>()
                .join(", "),
            text(&item, "constraints")
        );
        let mut e = Event {
            at: num(&item, "at"),
            kind: category.to_lowercase(),
            app: "Git".into(),
            source: "library".into(),
            title: text(&item, "title").into(),
            project: project.into(),
            url: link.clone(),
            text: body,
            ..Default::default()
        };
        if !privacy::prepare(&mut e, p) {
            continue;
        }
        e.url = link;
        // A local file has no immutable remote URL. Give it a revision marker
        // even when package version, timestamp and preview all remain equal.
        let sha = text(&item, "commit");
        if e.url.is_empty() && valid_commit(sha) {
            e.text.push_str(&format!("\n\nCommit {sha}"));
        }
        let existing: Option<(i64, bool)> = tx
            .query_row("SELECT id,(url!=?2 OR title!=?3 OR text!=?4 OR at!=?5 OR project!=?6 OR kind!=?7
                OR (?2='' AND EXISTS(SELECT 1 FROM details WHERE id=events.id AND json_extract(data,'$.commit')!=?8)))
                FROM events WHERE identity=?1", params![key,e.url,e.title,e.text,e.at,e.project,e.kind,text(&item,"commit")], |r| {
                Ok((r.get(0)?, r.get(1)?))
            })
            .optional()?;
        let id = if let Some((id, changed)) = existing {
            if changed {
                archive(&tx, id, root, &key, &item)?;
            }
            // Only reverse an automatic removal. An explicit rejection persists.
            tx.execute("UPDATE events SET rejected=0 WHERE id=?1 AND rejected=1
                AND EXISTS (SELECT 1 FROM details WHERE id=?1 AND json_extract(data,'$.unavailable')=1)",[id])?;
            if changed {
                tx.execute("UPDATE events SET at=?,kind=?,project=?,title=?,text=?,url=?,terms=?,shared=0 WHERE id=?",params![e.at,e.kind,e.project,e.title,e.text,e.url,search::index(&e),id])?;
            }
            id
        } else if let Some(id) = store::insert(&tx, &e, &key, None)? {
            id
        } else {
            continue;
        };
        ids.push(id);
        item["root"] = json!(root);
        tx.execute(
            "INSERT INTO details VALUES(?,?) ON CONFLICT(id) DO UPDATE SET data=excluded.data WHERE data!=excluded.data",
            params![id, item.to_string()],
        )?;
        count += 1;
    }
    if patterns.is_empty() || !ids.is_empty() {
        let mut stmt = tx.prepare(
            "SELECT e.id FROM events e JOIN details d ON e.id=d.id
            WHERE source='library' AND e.parent IS NULL AND json_extract(d.data,'$.root')=? AND rejected=0",
        )?;
        for entry in stmt.query_map([root], |row| row.get::<_, i64>(0))? {
            let id = entry?;
            if !ids.contains(&id) {
                tx.execute(
                    "UPDATE details SET data=json_set(data,'$.unavailable',1) WHERE id=?",
                    [id],
                )?;
                tx.execute("UPDATE events SET rejected=1,shared=0 WHERE id=?", [id])?;
            }
        }
    }
    tx.commit()?;
    Ok(json!(count))
}

pub fn perform(db: &mut Connection, p: &Preferences, r: &Value, now: i64) -> Result<Value> {
    let id = num(r, "id");
    let op = text(r, "op");
    match op {
        "agentSearch" | "agentFetch" | "agentRecent" if r["session"] == true => session(db, r, now),
        "agentSearch" | "agentFetch" | "agentRecent" | "agentHistory" => agent(db, p, r, now),
        "patterns" => patterns(db, p, r),
        "versions" => versions(db, p, id),
        "details" if store::by_id(db, id)?.is_some_and(|e| !readable(db, &e, p)) => Ok(Value::Null),
        "permitted" => {
            let mut e: Event = serde_json::from_value(r["event"].clone())?;
            if !privacy::prepare(&mut e, p) {
                return Ok(Value::Null);
            }
            Ok(json!(e))
        }
        "webClip" => {
            if p.paused || !p.activity || !p.visuals {
                return Ok(Value::Null);
            }
            let Some(source) = store::by_id(db, id)? else {
                return Ok(Value::Null);
            };
            if source.url.is_empty()
                || !matches!(source.kind.as_str(), "post" | "page" | "note")
                || !enabled(&source, p)
                || !parent_enabled(db, &source, p)
            {
                return Ok(Value::Null);
            }
            // Only a locally captured clip with the same exact URL and project
            // may illustrate this source. Never load remote metadata or images.
            let saved = db.query_row(
                "SELECT d.data FROM events e JOIN details d ON d.id=e.id WHERE e.kind='clip'
                AND e.source='screen' AND e.rejected=0 AND e.url=? AND e.project=? ORDER BY e.at DESC,e.id DESC LIMIT 1",
                params![source.url,source.project],|row| row.get::<_,String>(0)).optional()?;
            let Some(saved) = saved else {
                return Ok(Value::Null);
            };
            let clip: Value = serde_json::from_str(&saved)?;
            if r["cover"] == true {
                return Ok(clip["frames"][0].clone());
            }
            Ok(clip)
        }
        "details" => Ok(db
            .query_row("SELECT data FROM details WHERE id=?", [id], |row| {
                row.get::<_, String>(0)
            })
            .optional()?
            .map(|s| serde_json::from_str::<Value>(&s))
            .transpose()?
            .unwrap_or(Value::Null)),
        "neighbors" => {
            let time = store::by_id(db, id)?
                .ok_or("This event is no longer available.")?
                .at;
            let mut q=db.prepare(&format!("SELECT {} FROM events e WHERE rejected=0 AND source='screen' AND kind!='redraw' AND at BETWEEN ?1 AND ?2 ORDER BY abs(at-?3) LIMIT 12",store::COLUMNS))?;
            let mut rows = q
                .query_map([time - 75_000, time + 40_000, time], store::event)?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            rows.retain(|e| !privacy::private_chat(e));
            rows.sort_by_key(|e| e.at);
            Ok(json!(rows))
        }
        "clip" | "saveMemory" => {
            if p.paused || op == "clip" && !p.visuals {
                return Err("Enable capture in Athren Recall first.".into());
            }
            let mut e: Event = serde_json::from_value(r["event"].clone())?;
            e.at = now;
            e.source = if op == "clip" { "screen" } else { "memory" }.into();
            if op == "clip" {
                e.kind = "clip".into()
            } else if ![
                "term",
                "preference",
                "person",
                "decision",
                "project",
                "rejection",
                "convention",
                "correction",
            ]
            .contains(&e.kind.as_str())
            {
                return Err("Unknown memory category.".into());
            }
            if !privacy::prepare(&mut e, p) || e.text.is_empty() {
                return Err("This item is empty or excluded.".into());
            }
            let tx = db.transaction()?;
            if e.kind == "correction" {
                if e.title.trim().is_empty() || e.title.len() > 80 || e.text.len() > 140 {
                    return Err("Use a short spoken phrase and spelling.".into());
                }
                tx.execute(
                    "DELETE FROM events WHERE kind='correction' AND lower(title)=lower(?)",
                    [&e.title],
                )?;
            }
            let key = format!(
                "{op}:{}",
                chrono::Utc::now().timestamp_nanos_opt().unwrap_or(now)
            );
            let new = store::insert(&tx, &e, &key, None)?.ok_or("Recording is paused.")?;
            if op == "clip" {
                let data = r["details"].to_string();
                if data.len() > 960_000 || !r["details"]["frames"].is_array() {
                    return Err("The clip exceeded its storage budget.".into());
                }
                tx.execute("INSERT INTO details VALUES(?,?)", params![new, data])?;
            } else {
                tx.execute("UPDATE events SET pinned=1 WHERE id=?", [new])?;
            }
            tx.commit()?;
            Ok(json!(new))
        }
        "edit" => {
            let mut e = store::by_id(db, id)?
                .filter(|e| e.source == "memory" || e.kind == "note")
                .ok_or("Edit a memory or note. Source records are read-only.")?;
            if e.rejected || r["expected"].as_str().is_some_and(|body| body != e.text) {
                return Err("This item changed. Reopen it before editing.".into());
            }
            let original = std::mem::replace(&mut e.text, text(r, "body").into());
            if e.text.trim().is_empty() || !privacy::prepare(&mut e, p) {
                return Err("A memory needs text.".into());
            }
            let tx = db.transaction()?;
            if e.kind == "correction" && e.text.len() > 140 {
                return Err("Use a short corrected spelling.".into());
            }
            if original != e.text {
                // A revised note or memory cannot be cited retroactively.
                tx.execute("DELETE FROM attached WHERE source=?", [id])?;
            }
            if e.kind == "note" {
                tx.execute("DELETE FROM events WHERE parent=?", [id])?;
                store::index_links(&tx, p, &e, &format!("note:{id}:{now}"), id)?;
            }
            tx.execute(
                "UPDATE events SET text=?,terms=?,shared=0 WHERE id=?",
                params![e.text, search::index(&e), id],
            )?;
            tx.commit()?;
            Ok(json!(true))
        }
        "reject" => {
            let tx = db.transaction()?;
            if tx.execute(
                "UPDATE events SET rejected=NOT rejected,pinned=0,shared=0 WHERE id=?1 AND kind!='revision'
                    AND (source!='library' OR NOT EXISTS (SELECT 1 FROM details WHERE id=?1 AND json_extract(data,'$.unavailable')=1))",
                [id],
            )? != 1
            {
                return Ok(json!(false));
            }
            tx.execute("UPDATE events SET rejected=1,pinned=0,shared=0 WHERE parent=?1 AND kind!='revision' AND (SELECT rejected FROM events WHERE id=?1)=1",[id])?;
            tx.commit()?;
            Ok(json!(true))
        }
        _ => {
            // Approve exactly the text the user reviewed. A pending agent
            // proposal can change while it is open.
            if op == "pin"
                && let Some(expected) = r["expected"].as_str()
                && store::by_id(db, id)?.is_some_and(|e| e.text != expected)
            {
                return Err("This item changed. Reopen it before approving.".into());
            }
            let sql = match op {
                "pin" => "UPDATE events SET pinned=NOT pinned,rejected=0,
                   shared=CASE WHEN source='memory' AND pinned=1 THEN 0 ELSE shared END WHERE id=? AND kind NOT IN ('redraw','revision')",

                "share" => {
                    let Some(item) = store::by_id(db, id)? else {
                        return Ok(json!(false));
                    };
                    if !item.shared {
                        if privacy::private_chat(&item) {
                            return Ok(json!(false));
                        }
                        // One-click access reads each shared item only from its own project.
                        if !p.cross_project && !p.everywhere && p.scope.is_empty() {
                            return Err("Choose an agent project folder in Settings first.".into());
                        }
                        if !p.everywhere && !source_in_scope(db, &item, p) {
                            return Err("This reference belongs to a different project. Check the project in Agent access.".into());
                        }
                        if !eligible(db, &item, p, now) {
                            return Err(
                                "Enable its source and endorse observed memories before sharing."
                                    .into(),
                            );
                        }
                    }
                    "UPDATE events SET shared=NOT shared WHERE id=? AND rejected=0 AND kind NOT IN ('mail','message','call','clip','correction','rejection')"
                }
                "used" => "UPDATE events SET uses=uses+1 WHERE id=? AND rejected=0",
                _ => return Err("Unknown library operation.".into()),
            };
            Ok(json!(db.execute(sql, [id])? == 1))
        }
    }
}
