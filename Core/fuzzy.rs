// Typed prompts carry heavy typos ("tairff classfiicaiton") and dictation mishears
// names ("ethron"). The full-text index matches whole words, so such a word finds
// nothing. Correct it against the words of recent titles instead.
use crate::{Result, search};
use rusqlite::Connection;
use std::collections::HashSet;

// Edits allowed for a word of this length. Short words are left alone.
fn allowed(len: usize) -> usize {
    match len {
        0..=3 => 0,
        4..=5 => 1,
        6..=9 => 2,
        _ => 3,
    }
}

// Optimal string alignment distance (a swap counts once), None above `max`.
pub fn distance(a: &str, b: &str, max: usize) -> Option<usize> {
    let (a, b): (Vec<char>, Vec<char>) = (a.chars().collect(), b.chars().collect());
    if a.len().abs_diff(b.len()) > max {
        return None;
    }
    let mut rows = vec![vec![0usize; b.len() + 1]; a.len() + 1];
    for (i, row) in rows.iter_mut().enumerate() {
        row[0] = i;
    }
    for (j, cell) in rows[0].iter_mut().enumerate() {
        *cell = j;
    }
    for i in 1..=a.len() {
        let mut best = usize::MAX;
        for j in 1..=b.len() {
            let cost = usize::from(a[i - 1] != b[j - 1]);
            let mut d = (rows[i - 1][j] + 1)
                .min(rows[i][j - 1] + 1)
                .min(rows[i - 1][j - 1] + cost);
            if i > 1 && j > 1 && a[i - 1] == b[j - 2] && a[i - 2] == b[j - 1] {
                d = d.min(rows[i - 2][j - 2] + 1);
            }
            rows[i][j] = d;
            best = best.min(d);
        }
        if best > max {
            return None;
        }
    }
    let d = rows[a.len()][b.len()];
    (d <= max).then_some(d)
}

fn vowel(c: Option<char>) -> bool {
    c.is_some_and(|c| "aeiou".contains(c))
}

// The same word with a typo: one to three edits by length, the same first
// letter (a misheard first vowel may differ), never a word under four letters.
pub fn similar(typed: &str, word: &str) -> bool {
    if typed == word {
        return true;
    }
    let (a, b) = (typed.chars().next(), word.chars().next());
    if a != b && !(vowel(a) && vowel(b)) {
        return false;
    }
    let n = typed.chars().count().max(word.chars().count());
    typed.chars().count() >= 4 && distance(typed, word, allowed(n)).is_some()
}

// The one closest word, if no other word is as close.
pub fn closest<'a>(
    typed: &str,
    vocabulary: impl IntoIterator<Item = &'a String>,
) -> Option<&'a str> {
    // Fewest edits first, then the longest shared start ("clas" beats "cla").
    let mut best: Option<(&str, (usize, std::cmp::Reverse<usize>))> = None;
    let mut tie = false;
    let n = typed.chars().count();
    for word in vocabulary {
        if word == typed || !similar(typed, word) {
            continue;
        }
        let Some(d) = distance(typed, word, allowed(n.max(word.chars().count()))) else {
            continue;
        };
        let shared = typed
            .chars()
            .zip(word.chars())
            .take_while(|(a, b)| a == b)
            .count();
        let key = (d, std::cmp::Reverse(shared));
        match best {
            Some((_, b)) if key > b => {}
            Some((_, b)) if key == b => tie = true,
            _ => {
                best = Some((word, key));
                tie = false
            }
        }
    }
    best.filter(|_| !tie).map(|(w, _)| w)
}

// Words of the newest titles in the window. Bounded so a busy month stays cheap.
pub const TITLES: usize = 3000;
pub fn vocabulary(db: &Connection, begin: i64, end: i64) -> Result<HashSet<String>> {
    let mut stmt = db.prepare_cached(
        "SELECT title||' '||project FROM events WHERE at>=?1 AND at<?2 AND rejected=0
         AND kind NOT IN ('redraw','revision','message') ORDER BY at DESC LIMIT ?3",
    )?;
    let mut out = HashSet::new();
    for title in stmt.query_map(rusqlite::params![begin, end, TITLES as i64], |r| {
        r.get::<_, String>(0)
    })? {
        out.extend(
            search::terms(&title?, false)
                .into_iter()
                .filter(|w| w.chars().count() >= 4),
        );
    }
    Ok(out)
}

// Replace each key the index has never seen with its closest title word.
pub fn correct(db: &Connection, keys: &[String], begin: i64, end: i64) -> Result<Vec<String>> {
    let mut probe = db.prepare_cached("SELECT EXISTS(SELECT 1 FROM words WHERE words MATCH ?)")?;
    let mut unknown = Vec::new();
    for (i, k) in keys.iter().enumerate() {
        if k.chars().count() >= 4
            && !k.chars().any(|c| c.is_ascii_digit())
            && !probe.query_row([format!("\"{k}\"*")], |r| r.get::<_, bool>(0))?
        {
            unknown.push(i);
        }
    }
    if unknown.is_empty() {
        return Ok(keys.to_vec());
    }
    let words = vocabulary(db, begin, end)?;
    let mut out = keys.to_vec();
    for i in unknown {
        if let Some(fix) = closest(&keys[i], &words)
            && !out.iter().any(|k| k == fix)
        {
            out[i] = fix.to_owned();
        }
    }
    Ok(out)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::{Event, Preferences, store};

    #[test]
    fn his_typos_find_the_words_he_meant() {
        for (typed, meant) in [
            ("tairff", "tariff"),
            ("classfiicaiton", "classification"),
            ("dahsboard", "dashboard"),
            ("artfiact", "artifact"),
            ("reserach", "research"),
            ("ethron", "athren"),
            ("completley", "completely"),
        ] {
            assert!(similar(typed, meant), "{typed} -> {meant}");
        }
        for (typed, other) in [
            ("tariff", "traffic"),
            ("ui", "uk"),
            ("release", "research"),
            ("demo", "memo"),
        ] {
            assert!(!similar(typed, other), "{typed} !-> {other}");
        }
        let words: Vec<String> = ["classification", "clarification", "tariff"]
            .map(String::from)
            .into();
        assert_eq!(closest("classfiicaiton", &words), Some("classification"));
        assert_eq!(closest("tarifff", &words), Some("tariff"));
    }

    #[test]
    fn unknown_words_are_corrected_against_recent_titles_quickly() -> Result<()> {
        let db = store::open(std::path::Path::new(":memory:"), &"7f".repeat(32), false)?;
        let p = Preferences::default();
        let now = 1_797_105_600_000;
        for i in 0..TITLES as i64 {
            let e = Event {
                at: now - 1_000_000 - i * 1000,
                kind: "page".into(),
                app: "Google Chrome".into(),
                title: format!("Weekly report {i} for the logistics desk"),
                source: "screen".into(),
                ..Default::default()
            };
            store::record(&db, &p, e, &format!("bulk:{i}"))?;
        }
        let tab = Event {
            at: now - 60_000,
            kind: "page".into(),
            app: "Google Chrome".into(),
            title: "Tariff classification · GTM".into(),
            source: "screen".into(),
            ..Default::default()
        };
        store::record(&db, &p, tab, "tab")?;
        let keys: Vec<String> = ["tab", "right", "tairff", "classfiicaiton", "gtm"]
            .map(String::from)
            .into();
        let began = std::time::Instant::now();
        let fixed = correct(&db, &keys, 0, now + 1000)?;
        let took = began.elapsed();
        assert_eq!(fixed, ["tab", "right", "tariff", "classification", "gtm"]);
        assert!(took.as_millis() < 40, "{took:?}");
        // Known words and short words stay exactly as typed.
        assert_eq!(correct(&db, &keys[..2], 0, now + 1000)?, ["tab", "right"]);
        Ok(())
    }
}
