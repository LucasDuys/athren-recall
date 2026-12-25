// What he refers to but never had on screen: his other agent tabs, his own
// earlier prompts and his Wispr Flow calls. Read on demand from the local files
// each tool already keeps, never copied into the index, never sent anywhere.
// Each answer also says whether the draft only refers to the agent's own last
// reply ("can i see it"), in which case Recall attaches nothing.
use crate::{
    Event, Preferences, Result,
    fuzzy::{self, similar},
    import::{millis, project, readonly, useful},
    privacy, search,
    store::DAY,
    text,
};
use chrono::DateTime;
use rusqlite::{OptionalExtension, params};
use serde_json::{Value, json};
use std::collections::HashMap;
use std::fs;
use std::io::{BufRead, BufReader, Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::{LazyLock, Mutex};
use std::time::SystemTime;

#[derive(Clone, Default, Debug)]
pub struct Session {
    pub id: String,
    pub app: &'static str,
    pub cwd: String,
    pub path: String,
    pub title: String,
    pub first: String,
    pub latest: String,
    // The agent's text since the latest ask, its tail only.
    pub answer: String,
    pub start: i64,
    pub at: i64,
}

const ANSWER: usize = 4000;
const TAIL: u64 = 1 << 20;
const HEAD: u64 = 256 * 1024;
const LINE: u64 = 4 << 20;

pub(crate) fn tokens(s: &str) -> Vec<String> {
    s.to_lowercase()
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_owned)
        .collect()
}

fn keep_tail(s: &mut String, n: usize) {
    if s.len() > n {
        let mut cut = s.len() - n;
        while !s.is_char_boundary(cut) {
            cut += 1
        }
        s.drain(..cut);
    }
}

fn asked(s: &str) -> bool {
    let t = s.trim_start();
    useful(t)
        && !t.starts_with("Caveat:")
        && !t.starts_with("[Request interrupted")
        && !t.starts_with("<bash-")
        && !t.starts_with("<user-prompt-submit-hook>")
}

// Call `each` for every complete line from `offset`, stopping when it returns false.
// Returns the offset after the last complete line read.
pub(crate) fn lines(
    path: &Path,
    offset: u64,
    mut each: impl FnMut(&[u8]) -> bool,
) -> std::io::Result<u64> {
    let mut f = BufReader::new(fs::File::open(path)?);
    let mut at = offset;
    f.seek(SeekFrom::Start(offset))?;
    let mut buf = Vec::new();
    if offset > 0 {
        // Start on a line boundary.
        at += f.by_ref().take(LINE).read_until(b'\n', &mut buf)? as u64;
    }
    loop {
        buf.clear();
        let n = f.by_ref().take(LINE).read_until(b'\n', &mut buf)? as u64;
        if n == 0 || !buf.ends_with(b"\n") && n < LINE {
            return Ok(at);
        }
        if !each(&buf) {
            return Ok(at);
        }
        at += n;
    }
}

fn contains(hay: &[u8], needle: &[u8]) -> bool {
    hay.windows(needle.len()).any(|w| w == needle)
}

fn claude_text(content: &Value, user: bool) -> Option<String> {
    if let Some(s) = content.as_str() {
        return Some(s.to_owned());
    }
    let mut out = Vec::new();
    for block in content.as_array()? {
        match text(block, "type") {
            "text" => out.push(text(block, "text")),
            "tool_result" if user => return None,
            _ => {}
        }
    }
    (!out.is_empty()).then(|| out.join("\n"))
}

// One Claude Code transcript line. False once the line is after `until`.
pub(crate) fn claude_line(s: &mut Session, line: &[u8], until: i64) -> bool {
    let kinds: [&[u8]; 4] = [
        b"\"type\":\"user\"",
        b"\"type\":\"assistant\"",
        b"\"type\":\"ai-title\"",
        b"\"type\":\"last-prompt\"",
    ];
    if !kinds.iter().any(|k| contains(line, k)) {
        return true;
    }
    let Ok(v) = serde_json::from_slice::<Value>(line) else {
        return true;
    };
    let at = millis(text(&v, "timestamp"));
    if at > until {
        return false;
    }
    if s.cwd.is_empty() {
        s.cwd = text(&v, "cwd").into();
    }
    let side =
        v["isSidechain"].as_bool().unwrap_or(false) || v["isMeta"].as_bool().unwrap_or(false);
    match text(&v, "type") {
        "ai-title" => s.title = text(&v, "aiTitle").into(),
        "last-prompt" if s.latest.is_empty() => s.latest = text(&v, "lastPrompt").into(),
        "user" if !side => {
            if let Some(ask) = claude_text(&v["message"]["content"], true).filter(|t| asked(t)) {
                if s.first.is_empty() {
                    s.first = ask.clone();
                }
                s.latest = ask;
                s.answer.clear();
                s.at = s.at.max(at);
            }
        }
        "assistant" if !side => {
            if let Some(said) = claude_text(&v["message"]["content"], false) {
                if !s.answer.is_empty() {
                    s.answer.push('\n');
                }
                s.answer.push_str(&said);
                keep_tail(&mut s.answer, ANSWER);
            }
            s.at = s.at.max(at);
        }
        _ => {}
    }
    if s.start == 0 && at > 0 {
        s.start = at;
    }
    true
}

pub(crate) fn codex_line(s: &mut Session, line: &[u8], until: i64) -> bool {
    if !contains(line, b"_message\"") && !contains(line, b"session_meta") {
        return true;
    }
    let Ok(v) = serde_json::from_slice::<Value>(line) else {
        return true;
    };
    let at = millis(text(&v, "timestamp"));
    if at > until {
        return false;
    }
    let p = &v["payload"];
    match (text(&v, "type"), text(p, "type")) {
        ("session_meta", _) if s.cwd.is_empty() => s.cwd = text(p, "cwd").into(),
        ("event_msg", "user_message") if asked(text(p, "message")) => {
            let ask = text(p, "message").to_owned();
            if s.first.is_empty() {
                s.first = ask.clone();
            }
            s.latest = ask;
            s.answer.clear();
            s.at = s.at.max(at);
        }
        ("event_msg", "agent_message") => {
            if !s.answer.is_empty() {
                s.answer.push('\n');
            }
            s.answer.push_str(text(p, "message"));
            keep_tail(&mut s.answer, ANSWER);
            s.at = s.at.max(at);
        }
        _ => {}
    }
    if s.start == 0 && at > 0 {
        s.start = at;
    }
    true
}

// Live reads keep their place per transcript and parse only what was appended.
struct Cached {
    len: u64,
    offset: u64,
    session: Session,
}
static CACHE: LazyLock<Mutex<HashMap<PathBuf, Cached>>> = LazyLock::new(Default::default);

// The head for the first ask, the last megabyte for the rest. With `until` in
// the past (evaluation only), the whole transcript up to that moment.
fn read(
    path: &Path,
    base: Session,
    until: i64,
    line: fn(&mut Session, &[u8], i64) -> bool,
) -> Option<Session> {
    let len = fs::metadata(path).ok()?.len();
    let live = until == i64::MAX;
    let mut cache = CACHE.lock().ok()?;
    if live
        && let Some(c) = cache.get_mut(path)
        && c.len <= len
    {
        if c.len < len {
            let mut s = c.session.clone();
            c.offset = lines(path, c.offset, |l| line(&mut s, l, until)).ok()?;
            c.session = s;
            c.len = len;
        }
        return Some(c.session.clone());
    }
    let mut s = base;
    let from = if live { len.saturating_sub(TAIL) } else { 0 };
    if from > 0 {
        let mut head = s.clone();
        let mut read = 0;
        lines(path, 0, |l| {
            read += l.len() as u64;
            line(&mut head, l, until) && head.first.is_empty() && read < HEAD
        })
        .ok()?;
        s.first = head.first;
        s.start = head.start;
        s.cwd = head.cwd;
    }
    let offset = lines(path, from, |l| line(&mut s, l, until)).ok()?;
    if s.first.is_empty() {
        s.first = s.latest.clone();
    }
    if live {
        if cache.len() > 512 {
            cache.clear();
        }
        cache.insert(
            path.to_owned(),
            Cached {
                len,
                offset,
                session: s.clone(),
            },
        );
    }
    Some(s)
}

fn modified(path: &Path) -> i64 {
    fs::metadata(path)
        .and_then(|m| m.modified())
        .ok()
        .and_then(|t| t.duration_since(SystemTime::UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_millis() as i64)
}

fn excluded(p: &Preferences, names: &[&str]) -> bool {
    p.excluded_apps
        .iter()
        .any(|a| names.iter().any(|n| a.eq_ignore_ascii_case(n)))
}

// Claude Code and Codex sessions active between `since` and `until`.
pub fn recent(home: &Path, p: &Preferences, since: i64, until: i64) -> Vec<Session> {
    let mut out = Vec::new();
    if !p.agents || p.paused || !home.is_absolute() {
        return out;
    }
    if !excluded(p, &["Claude Code", "Claude"]) {
        let projects = home.join(".claude/projects");
        for dir in fs::read_dir(&projects).into_iter().flatten().flatten() {
            if dir.file_type().map_or(true, |t| !t.is_dir()) {
                continue;
            }
            for file in fs::read_dir(dir.path()).into_iter().flatten().flatten() {
                let path = file.path();
                let name = file.file_name().to_string_lossy().to_string();
                if !name.ends_with(".jsonl")
                    || name.starts_with("agent-")
                    || file.file_type().map_or(true, |t| !t.is_file())
                    || modified(&path) < since
                {
                    continue;
                }
                let base = Session {
                    id: name.trim_end_matches(".jsonl").into(),
                    app: "Claude Code",
                    path: path.to_string_lossy().into(),
                    ..Default::default()
                };
                if let Some(s) = read(&path, base, until, claude_line) {
                    out.push(s);
                }
            }
        }
    }
    if !excluded(p, &["Codex"]) {
        let dir = home.join(".codex");
        if let Ok(state) = readonly(&dir.join("state_5.sqlite"))
            && let Ok(mut stmt) = state.prepare(
                "SELECT id,rollout_path,cwd,coalesce(nullif(name,''),title,''),first_user_message FROM threads
                 WHERE archived=0 AND coalesce(memory_mode,'enabled')!='disabled'
                 AND source IN ('cli','vscode','desktop','appServer') AND updated_at>=?1 AND created_at<=?2",
            )
        {
            let rows = stmt.query_map(params![since / 1000, until / 1000], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?, r.get::<_, String>(2)?, r.get::<_, String>(3)?, r.get::<_, String>(4)?))
            });
            for (id, rollout, cwd, title, first) in rows.into_iter().flatten().flatten() {
                let Ok(path) = Path::new(&rollout).canonicalize() else { continue };
                if !dir.canonicalize().is_ok_and(|d| path.starts_with(d.join("sessions"))) {
                    continue;
                }
                let base = Session { id, app: "Codex", cwd, path: path.to_string_lossy().into(), title, ..Default::default() };
                if let Some(mut s) = read(&path, base, until, codex_line) {
                    if s.first.is_empty() {
                        s.first = first;
                    }
                    out.push(s);
                }
            }
        }
    }
    out.retain(|s| s.at >= since && s.at <= until && !s.first.is_empty());
    out
}

// The tab the draft is typed into. A title can exclude every possible match,
// never positively identify one. Two clients can display the same title.
// Claude Code titles its terminal with the session's AI title, a Codex CLI
// window reads "thread name | folder".
#[derive(Default)]
pub struct Current {
    pub session: String,
    pub title: String,
}
fn same_title(window: &str, session: &str) -> bool {
    let clean = |s: &str| {
        s.trim_start_matches(|c: char| !c.is_alphanumeric())
            .split(" | ")
            .next()
            .unwrap_or_default()
            .trim()
            .to_lowercase()
    };
    let (w, s) = (clean(window), clean(session));
    !w.is_empty() && w == s
}
impl Current {
    fn is(&self, s: &Session) -> bool {
        if !self.session.is_empty() {
            return s.id == self.session;
        }
        same_title(&self.title, &s.title)
    }
}

const STOP: &str = "a an the this that these those it its i you we me my our your they them he she his her and or but so to of in on at for with from by as is are was were be been am do does did done can could would should will may might must have has had not no yes ok okay just also too very really rn ngl lowk tf bro pls please now then than there here what which who when where why how all any some each every both more most other another such only own same into onto about over under again still even like want wanna need needs make made get got go going see look use using used put let know think thing things stuff one ones way lot bit sure if else because while up out off back down kind sort right left well actually maybe gonna gotta im ive dont doesnt didnt cant wont isnt before after through went go goes run runs ran running work works worked working check checked open opened read find found test tests say said word real live new add added remove fix fixed update updated change changed two three four five six first last next try tried show shown help start started keep kept done doing give take took call called think thought mean meant feel feels felt looks looked saw seen sure thing good great nice bad better best";
fn stop(w: &str) -> bool {
    STOP.split(' ').any(|s| s == w)
}
fn stem(w: &str) -> &str {
    for suffix in ["ing", "ed", "es", "s"] {
        if w.len() > suffix.len() + 3
            && let Some(s) = w.strip_suffix(suffix)
        {
            return s;
        }
    }
    w
}

const AGENT: [&str; 14] = [
    "session", "sessions", "tab", "tabs", "agent", "agents", "worker", "workers", "claude",
    "codex", "terminal", "chat", "window", "thread",
];
const SAW: [&str; 8] = [
    "saw", "seen", "watched", "read", "looked", "looking", "viewed", "visited",
];
const OUTSIDE: [&str; 24] = [
    "tab",
    "tabs",
    "window",
    "windows",
    "email",
    "emails",
    "mail",
    "gmail",
    "inbox",
    "call",
    "calls",
    "meeting",
    "meetings",
    "whisper",
    "wispr",
    "image",
    "images",
    "tweet",
    "tweets",
    "localhost",
    "youtube",
    "linkedin",
    "slack",
    "yesterday",
];
const YOURS: [&str; 26] = [
    "found",
    "made",
    "built",
    "said",
    "mentioned",
    "proposed",
    "listed",
    "suggested",
    "wrote",
    "did",
    "have",
    "gave",
    "sent",
    "created",
    "recommended",
    "described",
    "explained",
    "showed",
    "planned",
    "picked",
    "chose",
    "installed",
    "added",
    "changed",
    "fixed",
    "shipped",
];
// Words that send him outside the chat: a tab, mail, a call, a site, a time.
fn outside(t: &[String], prompt: &str) -> bool {
    prompt.contains("http")
        || prompt.contains("www.")
        || t.iter().any(|w| {
            OUTSIDE.contains(&w.as_str())
                || [
                    "transcript",
                    "screenshot",
                    "website",
                    "awhile",
                    "notion",
                    "whatsapp",
                ]
                .iter()
                .any(|x| similar(w, x))
        })
        // "i just saw", "i already read": what he saw is outside the chat, as "i saw" is.
        || t.windows(3).any(|w| {
            w[0] == "i" && ["just", "already", "recently"].contains(&w[1].as_str()) && SAW.contains(&w[2].as_str())
        })
        || t.windows(2).any(|w| {
            let (a, b) = (w[0].as_str(), w[1].as_str());
            a == "other" && AGENT.contains(&b)
                || a == "i" && SAW.contains(&b)
                || ["a", "while"].contains(&a) && ["while", "back", "ago"].contains(&b)
                || a == "last" && ["week", "night"].contains(&b)
                || a == "this" && ["morning", "afternoon", "evening"].contains(&b)
                || a == "on"
                    && [
                        "live",
                        "x",
                        "twitter",
                        "github",
                        "figma",
                        "deployed",
                        "localhost",
                        "prod",
                    ]
                    .contains(&b)
        })
}

fn about_reply(t: &[String]) -> bool {
    t.iter().any(|w| w == "your")
        || t.windows(2)
            .any(|w| w[0] == "you" && YOURS.contains(&w[1].as_str()))
        || editing_quote(t)
}

fn editing_quote(t: &[String]) -> bool {
    t.iter()
        .any(|w| matches!(w.as_str(), "quote" | "quotation"))
        && t.iter().any(|w| {
            matches!(
                w.as_str(),
                "grammar"
                    | "wording"
                    | "spelling"
                    | "reword"
                    | "rewrite"
                    | "proofread"
                    | "rephrase"
            )
        })
}

// Only narrow the lookup text. Never splice a chat reply into either the
// query or the user's draft. Keep time words and the original transfer verb.
fn mixed_query(prompt: &str) -> Option<String> {
    static JOIN: LazyLock<regex::Regex> = LazyLock::new(|| {
        regex::Regex::new(
            r"(?i)\s+(?:and|but|like|with|on|to|onto|for|using|then|while)\s+|[,.!?;]\s+",
        )
        .unwrap()
    });
    if !about_reply(&tokens(prompt)) {
        return None;
    }
    let verbs = [
        "use", "apply", "take", "match", "copy", "move", "make", "bring", "reuse",
    ];
    let cues = [
        "this",
        "that",
        "these",
        "those",
        "here",
        "there",
        "motion",
        "movement",
        "animation",
        "clip",
    ];
    let mut own = false;
    let mut other = false;
    let mut result = String::new();
    let mut from = 0;
    let mut before = 0;
    for (end, next) in JOIN
        .find_iter(prompt)
        .map(|m| (m.start(), m.end()))
        .chain([(prompt.len(), prompt.len())])
    {
        let part = &prompt[from..end];
        let t = tokens(part);
        let external = outside(&t, part);
        let local = about_reply(&t) && !external;
        if local {
            own = true;
            if from == 0 && t.first().is_some_and(|s| verbs.contains(&s.as_str())) {
                result.push_str(part.split_whitespace().next().unwrap_or_default());
            }
        } else {
            other |= external || t.iter().any(|w| cues.contains(&w.as_str()));
            if !result.is_empty() {
                result.push_str(if before == from {
                    " "
                } else {
                    &prompt[before..from]
                });
            }
            result.push_str(part);
        }
        before = if local { next } else { end };
        from = next;
    }
    (own && other).then_some(result)
}

// The draft only points at what the agent just said or made: "can i see it",
// "where is the artifact?", "what you found". Every word of a short draft, three of a longer one, in the reply's last 2,000 characters.
#[cfg(test)]
pub fn chat_reference(prompt: &str, answer: &str) -> bool {
    mixed_query(prompt).is_none() && within_reply(prompt, answer)
}

fn within_reply(prompt: &str, answer: &str) -> bool {
    // Quoted material can name a different client, mail or meeting. It is
    // data, even when it contains an imperative.
    if let Some((before, quoted)) = prompt.split_once(['"', '“'])
        && let Some((_, rest)) = quoted.rsplit_once(['"', '”'])
        && !rest.chars().any(char::is_alphanumeric)
        && editing_quote(&tokens(before))
        && !outside(&tokens(before), before)
    {
        return true;
    }
    let t = tokens(prompt);
    if outside(&t, prompt) {
        return false;
    }
    if about_reply(&t) {
        return true;
    }
    // A reply mentioning a visual item isn't proof it was actually received.
    if t.iter().any(|w| {
        matches!(
            w.as_str(),
            "this" | "these" | "here" | "clip" | "motion" | "animation" | "movement" | "transition"
        )
    }) {
        return false;
    }
    let answer = answer.trim();
    if answer.is_empty() {
        return false;
    }
    if t.iter()
        .any(|w| matches!(w.as_str(), "one" | "option" | "proposal" | "alternative"))
        && ["first", "second", "third", "fourth"]
            .iter()
            .enumerate()
            .any(|(i, n)| {
                t.iter().any(|w| w == n)
                    && answer.lines().any(|line| {
                        line.trim_start_matches([' ', '•', '⏺'])
                            .starts_with(&format!("{}.", i + 1))
                    })
            })
    {
        return true;
    }
    let content: std::collections::HashSet<&str> = t
        .iter()
        .filter(|w| {
            w.len() > 2
                && !stop(w)
                && !w.chars().all(|c| c.is_ascii_digit())
                && !AGENT.contains(&w.as_str())
        })
        .map(|w| stem(w))
        .collect();
    if content.is_empty() {
        return true;
    }
    let mut cut = answer.len().saturating_sub(2000);
    while !answer.is_char_boundary(cut) {
        cut += 1
    }
    let said = tokens(&answer[cut..]);
    let said: std::collections::HashSet<&str> = said.iter().map(|w| stem(w)).collect();
    content.iter().filter(|w| said.contains(*w)).count() >= content.len().min(3)
}

// "the other tab", "the ui tab", "msg the main tab", "the release session".
const TABS: [&str; 10] = [
    "tab",
    "tabs",
    "session",
    "sessions",
    "terminal",
    "terminals",
    "thread",
    "threads",
    "worker",
    "workers",
];
const NOT_TOPIC: &str = "tab tabs session sessions terminal terminals thread threads worker workers window windows agent agents claude codex chat other main another second first open opened running ran run called named msg message messages communicate talk speak ask tell send hand forward close end pause monitor merge interact investigate figure check whats doing working workng workign currently current right left next time today now again everything anything something new old blank same all both two three done waiting seperate separate independent indeptendant along additional stuff shi note ok okay pls please wanna gonna thing things access";
// A time word means an earlier session, never one to insert on its own.
const PAST: &str = "yesterday tonight monday tuesday wednesday thursday friday saturday sunday earlier before previously originally original ago last week morning night while awhile";
pub fn tab_cue(t: &[String]) -> bool {
    t.iter().any(|w| {
        TABS.contains(&w.as_str())
            || w.len() > 5 && (similar(w, "session") || similar(w, "terminal"))
    }) || t.iter().any(|w| w == "chat") && t.iter().any(|w| w == "from")
        || t.windows(2).any(|w| {
            ["other", "main", "another", "second"].contains(&w[0].as_str())
                && [
                    "claude", "codex", "agent", "agents", "chat", "window", "instance",
                ]
                .contains(&w[1].as_str())
        })
}

// Only an explicit source request may open the transcript index. "Fix this in
// the Ops thread" names a destination, and "the tab I saw" is a browser cue.
fn source_request(t: &[String]) -> bool {
    let has = |words: &[&str]| t.iter().any(|w| words.contains(&w.as_str()));
    tab_cue(t)
        && !has(&SAW)
        && has(&[
            "other",
            "another",
            "from",
            "compare",
            "search",
            "find",
            "show",
            "named",
            "called",
            "open",
            "summarize",
            "retrieve",
        ])
        && (has(&["other", "another"]) || !topic(t).is_empty())
        && (!has(&["in", "into", "here", "this"])
            || has(&["from", "other", "another", "find", "compare", "search"]))
        && !has(&["browser", "chrome", "safari", "firefox", "website"])
}
fn topic(t: &[String]) -> Vec<String> {
    let mut out: Vec<String> = Vec::new();
    for w in t {
        if !stop(w)
            && !NOT_TOPIC.split(' ').any(|x| x == w)
            && !similar(w, "session")
            && !out.contains(w)
        {
            out.push(w.clone())
        }
    }
    out
}

// Ten points for an exact word, seven for his typo of it, times the field's weight.
fn score(words: &[String], fields: &[(&str, i64)]) -> (i64, String) {
    let fields: Vec<(Vec<String>, i64)> = fields.iter().map(|(s, w)| (tokens(s), *w)).collect();
    let mut total = 0;
    let mut first = String::new();
    for word in words {
        let mut best = 0;
        for (field, weight) in &fields {
            let exact = field
                .iter()
                .any(|f| f == word || word.len() > 3 && stem(f) == stem(word));
            let typo = !exact && field.iter().any(|f| similar(word, f));
            best = best.max(if exact {
                10 * weight
            } else if typo {
                7 * weight
            } else {
                0
            });
        }
        if best > 0 && first.is_empty() {
            first = word.clone();
        }
        total += best;
    }
    (total, first)
}

fn hit(e: Event, reason: String, score: i64, selected: bool, quote: String) -> Value {
    json!({"event": e, "reason": reason, "score": score, "selected": selected, "quote": quote})
}

// The other sessions that fit the draft. One may be picked when it is clearly
// the only fit and the draft's own tab is known, so it can never be that tab.
pub fn tabs(
    p: &Preferences,
    prompt: &str,
    others: &[Session],
    known: bool,
    now: i64,
) -> Vec<Value> {
    let t = tokens(prompt);
    if !tab_cue(&t) {
        return vec![];
    }
    let words = topic(&t);
    // (all fields, title and asks only, first matching word, session)
    let mut ranked: Vec<(i64, i64, String, &Session)> = others
        .iter()
        .filter(|s| {
            now - s.at
                <= if words.is_empty() {
                    2 * 3_600_000
                } else {
                    3 * DAY
                }
        })
        .map(|s| {
            let folder = project(&s.cwd);
            let named = [
                (s.title.as_str(), 3),
                (s.first.as_str(), 2),
                (s.latest.as_str(), 2),
                (folder.as_str(), 2),
            ];
            let (strong, word) = score(&words, &named);
            let (said, other) = score(&words, &[(s.answer.as_str(), 1)]);
            (
                strong + said,
                strong,
                if word.is_empty() { other } else { word },
                s,
            )
        })
        .filter(|(n, _, _, _)| words.is_empty() || *n >= 14)
        .collect();
    ranked.sort_by_key(|(n, _, _, s)| std::cmp::Reverse((*n, s.at)));
    // Clearly the only fit: he names it the way its tab is titled ("the release
    // tab"), most of his topic words fit it, nothing else comes close, and no time
    // word points at an older session.
    let past = t.iter().any(|w| PAST.split(' ').any(|x| x == w));
    let fits = |s: &Session| {
        let titled = score(&words, &[(s.title.as_str(), 1)]).0 > 0;
        let named = words.iter().filter(|w| {
            score(
                &[(*w).clone()],
                &[
                    (s.title.as_str(), 1),
                    (s.first.as_str(), 1),
                    (s.latest.as_str(), 1),
                ],
            )
            .0 > 0
        });
        titled && named.count() * 2 >= words.len()
    };
    let only = !words.is_empty()
        && !past
        && match ranked.as_slice() {
            [one] => one.1 >= 20 && fits(one.3),
            [best, second, ..] => {
                best.1 >= 20 && best.1 >= 2 * second.1 && best.0 > second.0 && fits(best.3)
            }
            [] => false,
        };
    ranked
        .into_iter()
        .take(3)
        .enumerate()
        .map(|(i, (n, _, word, s))| {
            let e = Event {
                at: s.at,
                kind: "session".into(),
                app: s.app.into(),
                title: privacy::scrub(
                    if s.title.is_empty() {
                        &s.first
                    } else {
                        &s.title
                    },
                    p,
                    120,
                ),
                text: privacy::scrub(&format!("{}\n{}", s.first, s.latest), p, 1200),
                url: s.path.clone(),
                project: project(&s.cwd),
                source: if s.app == "Codex" { "codex" } else { "claude" }.into(),
                ..Default::default()
            };
            let mut excerpt = privacy::scrub(&s.answer, p, ANSWER);
            keep_tail(&mut excerpt, 280);
            let reason = if word.is_empty() {
                "Agent tab".to_owned()
            } else {
                format!("Agent tab · {word}")
            };
            hit(e, reason, n, i == 0 && only && known, excerpt)
        })
        .collect()
}

// Where an earlier prompt lives: Claude Code keeps the session id beside each
// line of its history, Codex beside each thread.
type Index = (PathBuf, u64, HashMap<i64, String>);
static SESSION_OF: LazyLock<Mutex<Index>> = LazyLock::new(Default::default);
fn claude_session(home: &Path, at: i64) -> Option<String> {
    let file = home.join(".claude/history.jsonl");
    let len = fs::metadata(&file).ok()?.len();
    let mut index = SESSION_OF.lock().ok()?;
    if index.0 != file || index.1 != len {
        let mut map = HashMap::new();
        lines(&file, 0, |l| {
            if let Ok(v) = serde_json::from_slice::<Value>(l)
                && let Some(t) = v["timestamp"].as_i64()
            {
                map.insert(t, text(&v, "sessionId").to_owned());
            }
            true
        })
        .ok()?;
        *index = (file, len, map);
    }
    index.2.get(&at).filter(|s| !s.is_empty()).cloned()
}
fn claude_path(home: &Path, id: &str) -> Option<String> {
    if id.is_empty() || !id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
        return None;
    }
    fs::read_dir(home.join(".claude/projects"))
        .ok()?
        .flatten()
        .map(|d| d.path().join(format!("{id}.jsonl")))
        .find(|p| p.is_file())
        .map(|p| p.to_string_lossy().into())
}
fn codex_path(home: &Path, thread: &str) -> Option<String> {
    let dir = home.join(".codex");
    let state = readonly(&dir.join("state_5.sqlite")).ok()?;
    let rollout: String = state
        .query_row("SELECT rollout_path FROM threads WHERE id=? AND coalesce(memory_mode,'enabled')!='disabled'", [thread], |r| r.get(0))
        .optional()
        .ok()??;
    let path = Path::new(&rollout).canonicalize().ok()?;
    dir.canonicalize()
        .is_ok_and(|d| path.starts_with(d.join("sessions")))
        .then(|| path.to_string_lossy().into())
}
fn transcript(home: &Path, e: &Event, identity: &str) -> Option<String> {
    let mut parts = identity.split(':');
    match (parts.next()?, parts.next()?) {
        ("desktop" | "rollout", thread) => codex_path(home, thread),
        ("history", "claude") => claude_path(home, &claude_session(home, e.at)?),
        _ => None,
    }
}

// "like i mentioned back in the day", "the feedback loop i did previously".
pub fn self_reference(t: &[String]) -> bool {
    const SAID: [&str; 6] = ["mentioned", "said", "asked", "wrote", "told", "described"];
    const DID: [&str; 7] = [
        "did",
        "discussed",
        "talked",
        "made",
        "built",
        "had",
        "tried",
    ];
    const BEFORE: [&str; 9] = [
        "previously",
        "before",
        "earlier",
        "back",
        "awhile",
        "ago",
        "originally",
        "yesterday",
        "while",
    ];
    t.windows(2)
        .any(|w| ["i", "we"].contains(&w[0].as_str()) && SAID.contains(&w[1].as_str()))
        || t.windows(2)
            .any(|w| ["i", "we"].contains(&w[0].as_str()) && DID.contains(&w[1].as_str()))
            && t.iter().any(|w| BEFORE.contains(&w.as_str()))
        || t.windows(3).any(|w| {
            ["my", "the", "our"].contains(&w[0].as_str())
                && ["original", "earlier", "previous", "first", "old"].contains(&w[1].as_str())
                && ["prompt", "prompts", "message", "ask", "request"].contains(&w[2].as_str())
        })
}

// His own earlier prompts on the topic, each pointing at its session. Suggestions only.
pub fn prompts(
    db: &rusqlite::Connection,
    p: &Preferences,
    home: &Path,
    prompt: &str,
    current: &Current,
    now: i64,
) -> Result<Vec<Value>> {
    let t = tokens(prompt);
    if !p.agents || !self_reference(&t) {
        return Ok(vec![]);
    }
    let from = crate::store::start(db, now, p)?;
    let keys: Vec<String> = fuzzy::correct(db, &search::terms(prompt, true), from, now)?
        .into_iter()
        .filter(|k| {
            !stop(k)
                && !"prompt mentioned previously originally original asked claude codex ahh forgot maybe idk tbh fr imma yeah"
                    .split(' ')
                    .any(|x| x == k)
        })
        .collect();
    if keys.is_empty() {
        return Ok(vec![]);
    }
    let pattern = keys
        .iter()
        .map(|k| format!("\"{k}\"*"))
        .collect::<Vec<_>>()
        .join(" OR ");
    let mut stmt = db.prepare_cached(&format!(
        "SELECT {},e.identity FROM words JOIN events e ON words.rowid=e.id WHERE words MATCH ?1
         AND e.kind IN ('prompt','voice') AND e.at>=?2 AND e.at<?3 AND e.rejected=0 ORDER BY rank LIMIT 96",
        crate::store::COLUMNS
    ))?;
    // Rare words carry the topic: weigh each by how few prompts use it, and want
    // an earlier prompt to hold at least half of the draft's weight.
    let total: f64 = db.query_row(
        "SELECT count(*) FROM events WHERE kind IN ('prompt','voice')",
        [],
        |r| r.get::<_, i64>(0),
    )? as f64;
    let mut count = db.prepare_cached(
        "SELECT count(*) FROM words JOIN events e ON words.rowid=e.id WHERE words MATCH ? AND e.kind IN ('prompt','voice')",
    )?;
    let mut weight = HashMap::new();
    for k in &keys {
        let n: i64 = count.query_row([format!("\"{k}\"*")], |r| r.get(0))?;
        weight.insert(k.clone(), (total / (1.0 + n as f64)).ln().max(0.0));
    }
    let whole: f64 = weight.values().sum();
    let need = keys.len().min(2);
    let mut found = Vec::new();
    for row in stmt.query_map(params![pattern, from, now - 120_000], |r| {
        Ok((crate::store::event(r)?, r.get::<_, String>(14)?))
    })? {
        let (e, identity) = row?;
        if !crate::collection::eligible(db, &e, p, now) || e.text.trim().is_empty() {
            continue;
        }
        let words = tokens(&e.text);
        let hits: Vec<&String> = keys
            .iter()
            .filter(|k| {
                words
                    .iter()
                    .any(|w| w == *k || k.len() > 3 && w.starts_with(k.as_str()))
            })
            .collect();
        let held: f64 = hits.iter().map(|k| weight[*k]).sum();
        if hits.len() < need || held < whole * 0.6 {
            continue;
        }
        let matched = (held * 10.0) as usize;
        let path = transcript(home, &e, &identity);
        if let (Some(path), false) = (&path, current.session.is_empty())
            && path.contains(&current.session)
        {
            continue;
        }
        found.push((matched, e, path.unwrap_or_default()));
    }
    found.sort_by_key(|(n, e, _)| std::cmp::Reverse((*n, e.at)));
    let mut seen = std::collections::HashSet::new();
    Ok(found
        .into_iter()
        .filter(|(_, e, _)| seen.insert(e.text.clone()))
        .take(3)
        .map(|(n, e, path)| {
            let quote = privacy::shorten(&e.text, 240);
            let event = Event {
                id: 0,
                url: path,
                ..e
            };
            hit(event, "Earlier prompt".into(), n as i64, false, quote)
        })
        .collect())
}

#[derive(Clone, Debug)]
pub struct Call {
    pub title: String,
    pub people: String,
    pub summary: String,
    pub at: i64,
    pub path: String,
}
// Wispr Flow keeps each meeting's title and summary in its own database and the
// transcript beside it. Read a private clone of the database, never the original.
static CALLS: LazyLock<Mutex<(String, i64, Vec<Call>)>> = LazyLock::new(Default::default);
pub fn calls(home: &Path, p: &Preferences, private: &Path, now: i64) -> Vec<Call> {
    if p.paused
        || !p.calls
        || !home.is_absolute()
        || !private.is_absolute()
        || excluded(p, &["Wispr Flow"])
    {
        return vec![];
    }
    let dir = home.join("Library/Application Support/Wispr Flow");
    let db = dir.join("flow.sqlite");
    let wal = dir.join("flow.sqlite-wal");
    let stamp = |f: &Path| {
        fs::metadata(f)
            .map(|m| format!("{}:{}", m.len(), modified(f)))
            .unwrap_or_default()
    };
    let key = stamp(&db) + "/" + &stamp(&wal);
    let Ok(mut cache) = CALLS.lock() else {
        return vec![];
    };
    if cache.0 == key && now - cache.1 < 60_000 {
        return cache.2.clone();
    }
    let clone = private.join(format!(
        "Read-{:08x}-0000-4000-8000-{:012x}.sqlite",
        std::process::id(),
        now as u64 & 0xffff_ffff_ffff
    ));
    let clean = |c: &Path| {
        for suffix in ["", "-wal", "-shm"] {
            let _ = fs::remove_file(format!("{}{suffix}", c.display()));
        }
    };
    let mut out = Vec::new();
    if fs::copy(&db, &clone).is_ok()
        && (!wal.exists() || fs::copy(&wal, format!("{}-wal", clone.display())).is_ok())
        && let Ok(c) = rusqlite::Connection::open(&clone)
    {
        let rows = c.prepare(
            "SELECT id,title,createdAt,coalesce(nullif(summaryPreview,''),summary,''),coalesce(participantNames,'') FROM Meetings
             WHERE isDeleted=0 AND contentWithheld=0 AND isTourDemo=0 AND trim(title)!='' ORDER BY createdAt DESC LIMIT 400",
        );
        if let Ok(mut rows) = rows {
            let list = rows.query_map([], |r| {
                Ok((
                    r.get::<_, String>(0)?,
                    r.get::<_, String>(1)?,
                    r.get::<_, String>(2)?,
                    r.get::<_, String>(3)?,
                    r.get::<_, String>(4)?,
                ))
            });
            for (id, title, created, summary, people) in list.into_iter().flatten().flatten() {
                let at = DateTime::parse_from_str(&created, "%Y-%m-%d %H:%M:%S%.f %:z")
                    .map_or(0, |t| t.timestamp_millis());
                if at == 0 || !id.chars().all(|c| c.is_ascii_alphanumeric() || c == '-') {
                    continue;
                }
                let folder = dir.join("meetings").join(&id);
                let path = ["refined.ndjson", "live.ndjson"]
                    .iter()
                    .map(|f| folder.join(f))
                    .find(|f| f.is_file())
                    .map(|f| f.to_string_lossy().into())
                    .unwrap_or_default();
                out.push(Call {
                    title,
                    people,
                    summary,
                    at,
                    path,
                });
            }
        }
    }
    clean(&clone);
    *cache = (key, now, out.clone());
    out
}

pub fn call_cue(t: &[String]) -> bool {
    t.iter().any(|w| {
        [
            "call",
            "calls",
            "meeting",
            "meetings",
            "wispr",
            "whisper",
            "notetaker",
        ]
        .contains(&w.as_str())
            || ["transcript", "transcripts", "transcription"]
                .iter()
                .any(|x| {
                    similar(w, x)
                        || w.chars().count() > 5
                            && x.starts_with(&w.chars().take(5).collect::<String>())
                })
    }) || t
        .windows(2)
        .any(|w| ["spoke", "talked", "speaking"].contains(&w[0].as_str()) && w[1] == "with")
}

// Calls that fit the draft: by title, people and summary, the newest when nothing names one.
pub fn call_hits(p: &Preferences, prompt: &str, calls: &[Call], now: i64) -> Vec<Value> {
    let t = tokens(prompt);
    if !call_cue(&t) {
        return vec![];
    }
    const NOT: &str = "call calls meeting meetings transcript transcripts wispr whisper notes recent latest last most read through entire";
    let words: Vec<String> = topic(&t)
        .into_iter()
        .filter(|w| !NOT.split(' ').any(|x| x == w) && !similar(w, "transcript"))
        .collect();
    let since = now - p.days * DAY;
    let mut ranked: Vec<(i64, String, &Call)> = calls
        .iter()
        .filter(|c| c.at >= since && c.at <= now)
        .map(|c| {
            let (n, w) = score(
                &words,
                &[
                    (c.title.as_str(), 3),
                    (c.people.as_str(), 3),
                    (c.summary.as_str(), 1),
                ],
            );
            (n, w, c)
        })
        .filter(|(n, _, _)| *n >= 20 || words.is_empty())
        .collect();
    ranked.sort_by_key(|(n, _, c)| std::cmp::Reverse((*n, c.at)));
    ranked
        .into_iter()
        .take(3)
        .map(|(n, word, c)| {
            let e = Event {
                at: c.at,
                kind: "call".into(),
                app: "Wispr Flow".into(),
                title: privacy::scrub(&c.title, p, 120),
                text: privacy::scrub(&format!("{}\n{}", c.people, c.summary), p, 1200),
                url: c.path.clone(),
                source: "wispr".into(),
                ..Default::default()
            };
            let quote = privacy::scrub(&c.summary, p, 280);
            let reason = if word.is_empty() {
                "Call".to_owned()
            } else {
                format!("Call · {word}")
            };
            hit(e, reason, n, false, quote)
        })
        .collect()
}

// A terminal can print a lookalike chevron. Corroborate only the exact
// already-visible user line against permitted, recent client input. No text
// from another turn is returned. A Recall draft alone is not a user turn.
fn confirmed_input(
    db: &rusqlite::Connection,
    p: &Preferences,
    r: &Value,
    now: i64,
) -> Result<bool> {
    let user = text(r, "previous");
    let scope = text(r, "project");
    if user.is_empty() || user.len() > 512 || scope.is_empty() || privacy::risky(user) {
        return Ok(false);
    }
    let source = if text(r, "client") == "Codex CLI" {
        "codex"
    } else {
        "claude"
    };
    let from = (now - DAY).max(crate::store::start(db, now, p)?);
    Ok(db.prepare_cached(
        "SELECT EXISTS(SELECT 1 FROM events e WHERE e.id IN (
            SELECT id FROM events WHERE kind='prompt' AND at BETWEEN ?1 AND ?2
            ORDER BY at DESC LIMIT 96
         ) AND rejected=0 AND project=?3 AND text=?4 AND title NOT GLOB 'Interrupted*' AND title NOT GLOB 'Failed*'
         AND (source=?5 OR (source='recall' AND EXISTS(
             SELECT 1 FROM aliases a WHERE a.target=e.id AND a.identity GLOB 'history:'||?5||':*'))))"
    )?.query_row(params![from, now, scope, user, source], |row| row.get(0))?)
}

pub fn perform(db: &rusqlite::Connection, p: &Preferences, r: &Value, now: i64) -> Result<Value> {
    let q = text(r, "query").trim();
    let none = json!({"quiet": false, "hits": []});
    if p.paused || q.is_empty() || privacy::has_references(q) || search::declines_context(q) {
        return Ok(none);
    }
    let home = Path::new(text(r, "home"));
    let current = Current {
        title: text(r, "title").into(),
        ..Default::default()
    };
    let enabled = match text(r, "client") {
        "Codex CLI" => !excluded(p, &["Codex CLI", "Codex"]),
        "Claude Code" => !excluded(p, &["Claude Code", "Claude"]),
        _ => false,
    };
    let answer = if p.agents
        && p.visible_text
        && enabled
        && (0..=1_500).contains(&now.saturating_sub(crate::num(r, "captured")))
    {
        text(r, "visible")
    } else {
        ""
    };
    let narrowed = mixed_query(q);
    if narrowed.is_none() && within_reply(q, answer) {
        return Ok(json!({"quiet": true, "hits": []}));
    }
    let q = narrowed.as_deref().unwrap_or(q);
    let t = tokens(q);
    let scope = text(r, "project");
    let in_scope =
        |name: &str| p.cross_project || !scope.is_empty() && scope.eq_ignore_ascii_case(name);
    let mut hits = vec![];
    if p.agents
        && !privacy::risky(q)
        && source_request(&t)
        && (p.cross_project || !scope.is_empty())
    {
        let others: Vec<_> = recent(home, p, now - 3 * DAY, i64::MAX)
            .into_iter()
            .filter(|s| s.at <= now && !current.is(s) && in_scope(&project(&s.cwd)))
            .collect();
        // A tab title is not proof of the active account or thread. A named
        // historical source is always an excerpt for review, never a path.
        hits = tabs(p, q, &others, false, now);
        for hit in &mut hits {
            hit["event"]["url"] = json!("");
            hit["event"]["text"] = json!("");
        }
    }
    if self_reference(&t)
        && t.iter().any(|word| {
            PAST.split(' ').any(|past| past == word)
                || matches!(word.as_str(), "prompt" | "prompts" | "older" | "previous")
        })
    {
        for mut hit in prompts(db, p, home, q, &current, now)? {
            if in_scope(text(&hit["event"], "project")) {
                hit["event"]["url"] = json!("");
                hits.push(hit);
            }
        }
    }
    if call_cue(&t) {
        let private = home.join("Library/Application Support/Athren Recall");
        hits.extend(call_hits(p, q, &calls(home, p, &private, now), now));
    }
    let confirmed = !answer.is_empty() && confirmed_input(db, p, r, now)?;
    Ok(json!({"quiet": false, "hits": hits, "query": narrowed, "confirmed": confirmed}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::store;

    fn line(v: Value) -> String {
        v.to_string() + "\n"
    }
    const NOW: i64 = 1_797_105_600_000;
    fn iso(ms: i64) -> String {
        DateTime::from_timestamp_millis(ms).unwrap().to_rfc3339()
    }

    // Three Claude Code tabs and one Codex thread in a private fake home.
    fn home() -> Result<PathBuf> {
        let home =
            std::env::temp_dir().join(format!("recall-sessions-{}-{}", std::process::id(), rand()));
        let project = home.join(".claude/projects/-Users-me-dev-Recall");
        fs::create_dir_all(&project)?;
        let claude = |id: &str, title: &str, asks: &[&str], answer: &str, at: i64| -> Result<()> {
            let mut s = String::new();
            for (i, ask) in asks.iter().enumerate() {
                let t = at - (asks.len() - i) as i64 * 60_000;
                s += &line(
                    json!({"type":"user","cwd":"/Users/me/dev/Recall","timestamp":iso(t),"message":{"role":"user","content":ask}}),
                );
                s += &line(
                    json!({"type":"assistant","timestamp":iso(t + 1000),"message":{"content":[{"type":"text","text":answer}]}}),
                );
            }
            s += &line(json!({"type":"ai-title","aiTitle":title,"sessionId":id}));
            fs::write(project.join(format!("{id}.jsonl")), s)?;
            Ok(())
        };
        claude(
            "aaaa-1",
            "Release 2 tag and deploy",
            &["cut the release", "tag it"],
            "Release 2 is tagged.",
            NOW - 600_000,
        )?;
        claude(
            "bbbb-2",
            "Recall pill UI polish",
            &["make the pill smaller", "the dropdown feels off"],
            "The pill is 28 pt now.",
            NOW - 300_000,
        )?;
        claude(
            "cccc-3",
            "Tariff classification eval",
            &["run the tariff classification eval"],
            "It ran to the end.",
            NOW - 120_000,
        )?;
        let codex = home.join(".codex/sessions/2026/12/14");
        fs::create_dir_all(&codex)?;
        let rollout = codex.join("rollout-dddd-4.jsonl");
        let mut s = line(
            json!({"type":"session_meta","timestamp":iso(NOW - 900_000),"payload":{"cwd":"/Users/me/dev/router"}}),
        );
        s += &line(
            json!({"type":"event_msg","timestamp":iso(NOW - 900_000),"payload":{"type":"user_message","message":"build the model router"}}),
        );
        s += &line(
            json!({"type":"event_msg","timestamp":iso(NOW - 890_000),"payload":{"type":"agent_message","message":"The router picks the cheap model first."}}),
        );
        fs::write(&rollout, s)?;
        let state = rusqlite::Connection::open(home.join(".codex/state_5.sqlite"))?;
        state.execute_batch("CREATE TABLE threads(id TEXT,rollout_path TEXT,cwd TEXT,name TEXT,title TEXT,first_user_message TEXT,archived INTEGER,memory_mode TEXT,source TEXT,updated_at INTEGER,created_at INTEGER)")?;
        state.execute(
            "INSERT INTO threads VALUES('dddd-4',?,'/Users/me/dev/router','','Model router','build the model router',0,'enabled','desktop',?,?)",
            params![rollout.to_string_lossy(), NOW / 1000 - 890, NOW / 1000 - 900],
        )?;
        Ok(home)
    }
    fn rand() -> u64 {
        static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed)
    }
    fn titles(v: &[Value]) -> Vec<(String, bool)> {
        v.iter()
            .map(|h| (text(&h["event"], "title").to_owned(), h["selected"] == true))
            .collect()
    }

    #[test]
    fn other_tabs_are_found_by_what_they_work_on_never_the_current_one() -> Result<()> {
        let home = home()?;
        let p = Preferences::default();
        let all = recent(&home, &p, NOW - 3 * DAY, NOW + 1000);
        assert_eq!(all.len(), 4);
        let current = Current {
            title: "✳ Recall pill UI polish".into(),
            ..Default::default()
        };
        let others: Vec<_> = all.iter().filter(|s| !current.is(s)).cloned().collect();
        assert_eq!(others.len(), 3);
        // His words, his typos.
        let pick = tabs(&p, "send these to the relase tab", &others, true, NOW);
        assert_eq!(titles(&pick)[0], ("Release 2 tag and deploy".into(), true));
        let pick = tabs(
            &p,
            "compare with the tab called tairff classfiicaiton",
            &others,
            true,
            NOW,
        );
        assert_eq!(
            titles(&pick)[0],
            ("Tariff classification eval".into(), true)
        );
        let pick = tabs(&p, "msg the router session", &others, true, NOW);
        assert_eq!(titles(&pick)[0], ("Model router".into(), true));
        assert_eq!(pick[0]["event"]["kind"], "session");
        assert!(text(&pick[0]["event"], "url").ends_with("rollout-dddd-4.jsonl"));
        assert_eq!(pick[0]["quote"], "The router picks the cheap model first.");
        // Unknown tab: never picked. Several fit "the other tab": offered, not picked.
        assert!(
            !tabs(&p, "send these to the release tab", &others, false, NOW)[0]["selected"]
                .as_bool()
                .unwrap()
        );
        let vague = tabs(&p, "look at the other tab", &others, true, NOW);
        assert_eq!(vague.len(), 3);
        assert!(vague.iter().all(|h| h["selected"] == false));
        // No tab words, no tab candidates.
        assert!(tabs(&p, "make the release smaller", &others, true, NOW).is_empty());
        // The draft's own tab never appears.
        assert!(
            titles(&tabs(&p, "the pill tab", &others, true, NOW))
                .iter()
                .all(|(t, _)| t != "Recall pill UI polish")
        );
        // Exclusions and the agent-history switch hold.
        let off = Preferences {
            agents: false,
            ..Default::default()
        };
        assert!(recent(&home, &off, NOW - 3 * DAY, NOW + 1000).is_empty());
        let no_codex = Preferences {
            excluded_apps: vec!["codex".into()],
            ..Default::default()
        };
        assert_eq!(recent(&home, &no_codex, NOW - 3 * DAY, NOW + 1000).len(), 3);
        // A past moment sees only what existed then.
        assert_eq!(recent(&home, &p, NOW - 3 * DAY, NOW - 400_000).len(), 3);
        fs::remove_dir_all(home)?;
        Ok(())
    }

    #[test]
    fn a_title_is_only_an_exclusion_never_a_conversation_identity() -> Result<()> {
        let home = home()?;
        let db = store::open(Path::new(":memory:"), &"1d".repeat(32), false)?;
        let p = Preferences::default();
        let request = |q: &str| json!({"query":q, "home":home, "title":"Recall pill UI polish", "project":"Recall"});
        let absent = perform(&db, &p, &request("Use that pill."), NOW)?;
        assert_eq!(absent["quiet"], false);
        assert_eq!(absent["hits"], json!([]));
        let lookup = perform(&db, &p, &request("Find the release tab."), NOW)?;
        assert_eq!(lookup["hits"][0]["selected"], false);
        assert_eq!(lookup["hits"][0]["event"]["url"], "");
        assert_eq!(lookup["hits"][0]["event"]["text"], "");
        assert_eq!(lookup["hits"][0]["quote"], "Release 2 is tagged.");
        let mut foreign = request("Find the release tab.");
        foreign["project"] = json!("Other");
        assert_eq!(perform(&db, &p, &foreign, NOW)?["hits"], json!([]));
        let destination = perform(&db, &p, &request("Fix that in the release thread."), NOW)?;
        assert_eq!(destination["hits"], json!([]));
        let ui = perform(&db, &p, &request("Build a release tab."), NOW)?;
        assert_eq!(ui["hits"], json!([]));
        let quote = perform(
            &db,
            &p,
            &request("Fix the wording of this quote: “Find the release tab.”"),
            NOW,
        )?;
        assert_eq!(quote["hits"], json!([]));
        assert_eq!(quote["quiet"], true);
        fs::remove_dir_all(home)?;
        Ok(())
    }

    #[test]
    fn a_visible_choice_needs_a_recent_user_input_and_current_access() -> Result<()> {
        let db = store::open(Path::new(":memory:"), &"1d".repeat(32), false)?;
        let prefs = Preferences::default();
        let chat = json!({
            "query":"Use that motion.", "project":"Example", "client":"Codex CLI", "captured":NOW,
            "visible":"I can try that.", "previous":"I choose the silver spiral."
        });
        let confirmed = |r: &Value, p: &Preferences| -> Result<bool> {
            let result = perform(&db, p, r, NOW)?;
            assert!(!result.to_string().contains("silver"));
            Ok(result["confirmed"] == true)
        };
        let mut event = Event {
            at: NOW - 10_000,
            kind: "prompt".into(),
            app: "Codex".into(),
            project: "Example".into(),
            source: "recall".into(),
            text: text(&chat, "previous").into(),
            ..Default::default()
        };
        store::record(&db, &prefs, event.clone(), "draft")?;
        assert!(!confirmed(&chat, &prefs)?);
        event.source = "codex".into();
        let accepted = store::record(&db, &prefs, event, "desktop:fixture:1")?.unwrap();
        assert!(confirmed(&chat, &prefs)?);
        for (field, value) in [
            ("project", json!("Other")),
            ("client", json!("Claude Code")),
            ("captured", json!(NOW - 1_501)),
            ("captured", json!(NOW + 1)),
            ("previous", json!("I choose a different spiral.")),
            ("visible", json!("")),
        ] {
            let mut other = chat.clone();
            other[field] = value;
            assert!(!confirmed(&other, &prefs)?, "{field}");
        }
        let denied = Preferences {
            agents: false,
            ..Default::default()
        };
        assert!(!confirmed(&chat, &denied)?);
        let denied = Preferences {
            visible_text: false,
            ..Default::default()
        };
        assert!(!confirmed(&chat, &denied)?);
        let denied = Preferences {
            excluded_apps: vec!["Codex".into()],
            ..Default::default()
        };
        assert!(!confirmed(&chat, &denied)?);
        store::forget(&db, accepted)?;
        assert!(!confirmed(&chat, &prefs)?);
        Ok(())
    }

    #[test]
    fn chat_and_external_mentions_are_independent() -> Result<()> {
        let db = store::open(Path::new(":memory:"), &"1d".repeat(32), false)?;
        let prefs = Preferences::default();
        for (request, wanted) in [
            (
                "Use your second option with the movement from this morning.",
                "Use the movement from this morning.",
            ),
            ("Apply that motion to your sidebar", "Apply that motion"),
            (
                "Keep your plan but move this button like that animation",
                "move this button like that animation",
            ),
            (
                "Keep your layout but use the clip I saw",
                "use the clip I saw",
            ),
            (
                "Use the layout you made with that transition",
                "Use that transition",
            ),
        ] {
            let result = perform(&db, &prefs, &json!({"query":request}), NOW)?;
            assert_eq!(result["quiet"], false, "{request}");
            assert_eq!(result["query"], wanted, "{request}");
            assert_eq!(result["hits"], json!([]));
        }
        assert!(chat_reference(
            "Keep your plan and show me your second option.",
            ""
        ));
        assert!(!chat_reference(
            "Use your layout with this animation.",
            "Your layout with this animation."
        ));
        assert!(!chat_reference(
            "Use that motion.",
            "Maybe use that motion."
        ));
        assert!(!chat_reference(
            "Same thing on this one.",
            "The same thing works here."
        ));
        Ok(())
    }

    #[test]
    fn a_reference_to_the_agents_own_reply_stays_quiet() {
        let reply = "I published the status page artifact. Points 2 and 3 need your call: the export card and the route.";
        for quiet in [
            "can i see it",
            "where is the artifact?",
            "what about points 2 and 3 on the status page",
            "go with what you found",
            "ok do that",
        ] {
            assert!(chat_reference(quiet, reply), "{quiet}");
        }
        for outside in [
            "look at the other tab",
            "the email from a while back",
            "open the latest meeting transcirpt",
            "i saw this on x",
            "use this https://patterns.example",
            "the dashboard on live",
        ] {
            assert!(!chat_reference(outside, reply), "{outside}");
        }
        // The test sentence, typed under a reply that quotes it: still outside.
        let quoting =
            "Type make that sidebar move like that animatoin i just saw in your router tab.";
        assert!(!chat_reference(
            "make that sidebar move like that animatoin i just saw",
            quoting
        ));
        // Without the reply only an explicit "you made / your" counts.
        assert!(!chat_reference("can i see it", ""));
        assert!(chat_reference("show me your plan", ""));
        assert!(chat_reference(
            "Show me the second one again.",
            "1. Grid.\n2. Cards."
        ));
        assert!(!chat_reference(
            "Use the second one I saw.",
            "1. Grid.\n2. Cards."
        ));
    }

    #[test]
    fn earlier_prompts_point_at_their_session_and_are_never_picked() -> Result<()> {
        let home = home()?;
        let db = store::open(Path::new(":memory:"), &"3c".repeat(32), false)?;
        let p = Preferences::default();
        let at = NOW - 5 * DAY;
        fs::write(
            home.join(".claude/history.jsonl"),
            line(
                json!({"display":"set up a feedback loop for ui changes","timestamp":at,"project":"/Users/me/dev/Recall","sessionId":"aaaa-1"}),
            ),
        )?;
        let e = Event {
            at,
            kind: "prompt".into(),
            app: "Claude Code".into(),
            source: "claude".into(),
            title: "Claude Code prompt".into(),
            text: "set up a feedback loop for ui changes".into(),
            project: "Recall".into(),
            ..Default::default()
        };
        store::record(&db, &p, e, &format!("history:claude:{at}:1"))?;
        let found = prompts(
            &db,
            &p,
            &home,
            "use the feedback loop i did previously for the ui",
            &Current::default(),
            NOW,
        )?;
        assert_eq!(found.len(), 1);
        assert_eq!(found[0]["selected"], false);
        assert!(text(&found[0]["event"], "url").ends_with("aaaa-1.jsonl"));
        assert!(
            prompts(
                &db,
                &p,
                &home,
                "use the feedback loop for the ui",
                &Current::default(),
                NOW
            )?
            .is_empty()
        );
        let mine = Current {
            session: "aaaa-1".into(),
            ..Default::default()
        };
        assert!(
            prompts(
                &db,
                &p,
                &home,
                "the feedback loop i did previously",
                &mine,
                NOW
            )?
            .is_empty()
        );
        fs::remove_dir_all(home)?;
        Ok(())
    }

    #[test]
    fn calls_come_from_a_clone_of_wispr_and_are_only_offered() -> Result<()> {
        let home = home()?;
        let dir = home.join("Library/Application Support/Wispr Flow");
        let private = home.join("Library/Application Support/Athren Recall");
        fs::create_dir_all(dir.join("meetings/m-1"))?;
        fs::create_dir_all(&private)?;
        fs::write(dir.join("meetings/m-1/refined.ndjson"), "{}\n")?;
        let c = rusqlite::Connection::open(dir.join("flow.sqlite"))?;
        c.execute_batch(
            "CREATE TABLE Meetings(id TEXT,title TEXT,createdAt TEXT,summaryPreview TEXT,summary TEXT,participantNames TEXT,isDeleted INT,contentWithheld INT,isTourDemo INT);
             INSERT INTO Meetings VALUES('m-1','Sam pilot call','2026-12-14 09:00:00.000 +00:00','Sam wants the export route','', 'Sam',0,0,0),
             ('m-2','Old withheld call','2026-12-13 09:00:00.000 +00:00','','','',0,1,0);",
        )?;
        drop(c);
        let before = fs::read(dir.join("flow.sqlite"))?;
        let p = Preferences::default();
        let now = DateTime::parse_from_rfc3339("2026-12-14T12:00:00Z")
            .unwrap()
            .timestamp_millis();
        let list = calls(&home, &p, &private, now);
        assert_eq!(list.len(), 1);
        assert_eq!(fs::read(dir.join("flow.sqlite"))?, before);
        assert_eq!(fs::read_dir(&private)?.count(), 0);
        let hits = call_hits(&p, "go over the call with sam", &list, now);
        assert_eq!(titles(&hits), [("Sam pilot call".into(), false)]);
        assert!(text(&hits[0]["event"], "url").ends_with("refined.ndjson"));
        assert_eq!(
            call_hits(&p, "open the latest meeting transcirpt", &list, now).len(),
            1
        );
        assert!(call_hits(&p, "fix the export route", &list, now).is_empty());
        let off = Preferences {
            calls: false,
            ..Default::default()
        };
        assert!(calls(&home, &off, &private, now + 61_000).is_empty());
        fs::remove_dir_all(home)?;
        Ok(())
    }
}
