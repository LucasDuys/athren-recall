use crate::{Event, Preferences};
use regex::{Captures, Regex};
use std::{ops::Range, sync::LazyLock};
use url::Url;

static SECRET: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
    r#"(?ix)(?:-----BEGIN[^\n-]*PRIVATE\sKEY-----[\s\S]*)"#,
    r#"|(?:\b(?:password|passwd|passphrase|access[_\x20-]?token|refresh[_\x20-]?token|api[_\x20-]?(?:token|key)|id[_\x20-]?token|client[_\x20-]?secret|auth(?:orization)?|bearer|session[_\x20-]?id|secret|cookie|set-cookie|otp|verification\s+code)["']*\s*(?:[:=]\s*|\s+(?:is\s+)?)(?:bearer\s+)?(?:"(?:\\.|[^"\\\n])*(?:"|$)|'(?:\\.|[^'\\\n])*(?:'|$)|[^\s"',;]+))"#,
    // A setting's name joined with underscores (DB_PASSWORD, STRIPE_SECRET_KEY), only with its value on the same line. A
    // reference to another setting ($NAME, ${{ secrets.NAME }}, <your password>) is no value.
    r#"|\b(?:(?-i:(?:[A-Z0-9]+_)*(?:PASSWORD|PASSWD|PASSPHRASE|SECRET|TOKEN|API_?KEY|ACCESS_KEY|PRIVATE_KEY|CREDENTIALS?)(?:_(?:KEY|ACCESS_KEY|KEY_BASE|PROD|DEV|TEST|LIVE|STAGING|[0-9]+))?)|(?:[a-z0-9]+_)+(?:password|passwd|passphrase|secret))["']?[\x20\t]*[:=][\x20\t]*(?:"[^"$<\n][^"\n]*"?|'[^'$<\n][^'\n]*'?|[^\s"',;$<({][^\s"',;]*)"#,
    r#"|\b(?:sk[-_]|rk_live_|gh[pousr]_|github_pat_|xox[baprs]-|glpat-|AIza|AKIA|ASIA|hf_|eyJ)[\w./+=-]{10,}"#,
    r#"|\b(?:\d[\x20-]?){12,17}\d\b|\b[A-Fa-f0-9]{40,}\b"#,
    r#"|(?:[a-z][a-z0-9+.-]*://)[^/\s]*:[^/\s]*@[^\s]+"#
)).unwrap()
});

static URLS: LazyLock<Regex> = LazyLock::new(|| Regex::new(r#"(?i)https?://[^\s<>"'`]+"#).unwrap());
// Private windows are kept like ordinary pages on this Mac (by design),
// but their labels never leave it: Ask Claude skips them.
static PRIVATE_WINDOW: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)\b(inc[oó]gnito|inprivate|private (browsing|window|tab)|privé(navigatie|venster|tabblad)|inkognito|navigation privée|privates fenster|navegación privada|ventana privada|privat surfen)\b|\b(brave|opera|vivaldi|orion)\b[^\n]{0,8}\((private|privé|privat|privée|privada|tor)\)").unwrap()
});
pub fn private_window(label: &str) -> bool {
    PRIVATE_WINDOW.is_match(label)
}

pub fn unverified_web(e: &Event, p: &Preferences) -> bool {
    if e.id <= 0 || e.id > p.unverified_web_through || e.source != "screen" {
        return false;
    }
    // Prior pointer events and bare window visits can lack a URL.
    let app = e.app.to_lowercase();
    !e.url.is_empty()
        || matches!(e.kind.as_str(), "page" | "post")
        || matches!(
            app.as_str(),
            "arc" | "zen" | "dia" | "atlas" | "opera" | "orion"
        )
        || [
            "browser",
            "chrome",
            "chromium",
            "safari",
            "firefox",
            "waterfox",
            "edge",
            "brave",
            "vivaldi",
            "duckduckgo",
            "chatgpt atlas",
        ]
        .iter()
        .any(|name| app.contains(name))
}

static PRIVATE: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
    r"(?i)\b(1password|bitwarden|keychain access|private key|recovery (phrase|key)|seed phrase|one.time (pass(code|word)|code)|two.factor authentication|verification code|passwords?|proctoring|schoolyear|pinentry|credit card|security code|authenticator)\b"
).unwrap()
});

pub fn sensitive(s: &str) -> bool {
    PRIVATE.is_match(s) || !told(s).is_empty()
}

// A redacted label can still be present verbatim in a screenshot.
pub fn sensitive_visual(labels: &str) -> bool {
    sensitive(labels)
        || risky(labels)
        || SECRET
            .find_iter(labels)
            .any(|m| !goods_row(labels, m.range()))
}

// For the prompt to a coding agent, where "password", "API key" or "auth" are everyday words: whether the text holds a
// secret's own value. `sensitive_visual` goes by the topic and stays the rule for everything that is stored, shown to
// other tools or written to people. When a label is followed by something that is no known type, placeholder, code or
// sentence, it counts as a value: hiding one piece too many costs little.
pub fn secret_value(text: &str) -> bool {
    known_value(text) || !told(text).is_empty()
}
fn known_value(text: &str) -> bool {
    one_time_code(text) || other_value(text)
}
fn other_value(text: &str) -> bool {
    // Claude Code draws its tables with lines of their own.
    let text = &text.replace(['│', '├', '┼', '┤', '┌', '┬', '┐', '└', '┴', '┘'], "|");
    KEYS.captures_iter(text)
        .any(|c| dense(c.iter().flatten().last().map_or("", |m| m.as_str())))
        || key_body(text)
        || LOGIN.captures_iter(text).any(|c| {
            let value = c.iter().flatten().last().map_or("", |m| m.as_str());
            !placeholder(value) && !known(value) && !names_secret(value)
        })
        || phrase(text)
        || column(text)
        || LATER
            .captures_iter(text)
            .any(|c| random(&c[1]) && dense(&c[1]) && !placeholder(&c[1]))
        || LABEL.captures_iter(text).any(|c| labelled(text, &c))
        || PASS.captures_iter(text).any(|c| {
            plain(
                c.iter().flatten().last().map_or("", |m| m.as_str()),
                "password",
            )
        })
        || NAMED_KEY
            .captures_iter(text)
            .any(|c| dense(&c[1]) && !placeholder(&c[1]) && !expression(&c[1]))
}
// "pass" is a password only as a setting's name (SMTP_PASS, db_pass), or with a quoted value or none but "=" between.
static PASS: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        r#"\b(?:(?:[A-Z0-9]+_)+PASS|(?i:db|smtp|mail|email|user|admin|root|mysql|pg|postgres|redis|ftp|imap|sql)_?(?i:pass))["']?\s*[:=]\s*["'`]?([^\s"'`,;}]+)"#,
        r#"|(?i:\bpass)["']?\s*[:=]\s*["'`]([^\s"'`]+)["'`]|(?i:\bpass)=([^\s"'`,;&}]+)"#
    ))
    .unwrap()
});
// Any other setting that ends in _KEY, by a long generated value.
static NAMED_KEY: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"\b(?:[A-Z0-9]+_)+KEY["']?\s*[:=]\s*["'`]?([^\s"'`,;}]{16,})"#).unwrap()
});

// Prefixes that only keys have, and password hashes.
static KEYS: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(concat!(
        r"\bsk-([A-Za-z0-9_-]{12,})|\b[sr]k_(?:live|test)_([A-Za-z0-9]{8,})|\bgh[pousr]_([A-Za-z0-9]{12,})|\bgithub_pat_([A-Za-z0-9_]{12,})",
        r"|\bxox[baprs]-([A-Za-z0-9-]{8,})|\bglpat-([\w-]{8,})|\bAIza([\w-]{12,})|\b(?:AKIA|ASIA)([A-Z0-9]{10,})|\bhf_([A-Za-z0-9]{12,})",
        r"|\bnpm_([A-Za-z0-9]{12,})|\bwhsec_([A-Za-z0-9+/=]{8,})|\beyJ([A-Za-z0-9_-]{10,})|\$2[aby]\$\d\d\$([./A-Za-z0-9]{12,})|\$argon2\w{1,2}\$(\S{12,})"
    )).unwrap()
});
// A name and a password in a link, or for curl.
static LOGIN: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(
        r#"(?i)\b[a-z][a-z0-9+.-]*://[^/\s:@'"]*:([^/\s@'"]+)@|(?:^|\s)(?:-u|--user)[\s=]+["']?[^\s:"']+:([^\s"']+)|\bsshpass\s+-p\s*["']?([^\s"']+)|\bmysql\w*\b[^\n]*\s-p([^\s"']+)"#,
    )
    .unwrap()
});
static LABEL: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)(password|passwd|passphrase|pass phrase|passcode|wachtwoord|toegangscode|passwort|kennwort|contraseña|mot de passe|pwd|pw|secret|token|api[_ -]?key|access[_ -]?key|private[_ -]?key|licen[cs]e[_ -]?key|signing[_ -]?key|encryption[_ -]?key|credentials?|authorization|bearer|cookie|session[_ -]?id|pin|otp)(?:_?(?:access_?key|key_?base|key|value|prod|dev|test|live|staging|\d{1,2}))*").unwrap()
});
// "The API key you asked for is: Tulip88Gate42"
static LATER: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r#"(?i)\b(?:password|passphrase|passcode|secret|token|api[ -]?key|access[ -]?key|wachtwoord|passwort)\b[^\n.:]{1,60}:\s*["'`*]*([A-Za-z0-9_-]{10,})\b"#).unwrap()
});
static ALGORITHM: LazyLock<Regex> = LazyLock::new(|| {
    Regex::new(r"(?i)^(?:(?:[hre]|p)s(?:256|384|512)|sha-?\d+\w*|md5|argon2\w*|bcrypt\w*|scrypt\w*|pbkdf2\w*|oauth-?2[\d.]*|base(?:32|58|64)\w*|utf-?(?:8|16)|aes-?\d+\S*|ed25519|x(?:25519|509)\w*|p(?:256|384)|https?\S*|ipv[46]|tls\S*|v\d[\w.]*|\d+(?:ms|s|m|h|d|w|px|pt|kb|mb|gb|k|x|am|pm|th|nd|rd|st|min|hours?|chars?|bits?|bytes?|days?))$").unwrap()
});
// Types, states, code and the way a sentence starts. After a label none of these is its value.
const KNOWN: &str = " string str text varchar char bytes byte number int integer float double bool boolean any unknown object array list dict map set none null nil undefined void never \
true false yes no on off optional required missing invalid expired incorrect wrong valid ok okay unset empty hidden redacted masked found changed updated reset revoked rotated refreshed stored \
saved hashed encrypted default input output field type types name names header headers query path body eof include omit same-origin option some self this await new async function lambda return \
returns if else elif not and or is in for to from with without the a an it its it's we you your my our he she they his her their there here that these those what which who how why where always only once now \
then when while see use used uses using must should may might can cannot can't will would was were are be been has have had having min max minimum maximum at least flag argument pass passes \
fail fails failed passed todo tbd n/a raise throw throws print continue break yield assert try def let const var static public private protected readonly final export import fix fixes fixed add adds added \
remove removes removed move moves moved make makes made keep keeps kept check checks checked show shows shown hide hides rename renamed trim trims clear clears cleared reject rejects rejected \
allow allows allowed require requires update updates change changes drop drops dropped handle handles store stores hash hashes validate validates test tests support supports disable disabled \
enable enabled refactor improve shorter shorten better longer length too less more each every one two three all both also still same different done works working unchanged ready pending \
skipped blocked open opens closed before after until as by of so but because about around roughly per start starts end ends write writes read reads send sends sent get gets ask asks rotate rotates load loads loaded paste copy generate \
generated create creates created delete deletes deleted expires first second last next enter please forgot short long strong weak old current error warning example minimaal maximaal minstens verplicht vergeten onjuist ongeldig verlopen wijzigen wijzig herstellen herstel nieuw nieuwe oud mindestens erforderlich vergessen falsch abgelaufen neu neues ";

fn known(word: &str) -> bool {
    let w = word
        .trim_matches(|c: char| !c.is_alphanumeric())
        .to_lowercase();
    !w.is_empty() && KNOWN.contains(&format!(" {w} "))
}
// "newPassword", "user_token", "secret": a name in code, not a value. "monkey" is one word and could be one.
fn names_secret(word: &str) -> bool {
    let mut parts = vec![String::new()];
    let mut lower = false;
    for c in word.chars() {
        if !c.is_alphabetic() || c.is_uppercase() && lower {
            parts.push(String::new());
        }
        if c.is_alphabetic() {
            parts.last_mut().unwrap().extend(c.to_lowercase());
        }
        lower = c.is_lowercase();
    }
    !word.chars().any(|c| c.is_ascii_digit())
        && parts.iter().any(|p| {
            [
                "password",
                "passwd",
                "pass",
                "pwd",
                "passphrase",
                "secret",
                "secrets",
                "token",
                "tokens",
                "key",
                "keys",
                "credential",
                "credentials",
                "cookie",
                "hash",
                "session",
                "value",
            ]
            .contains(&p.as_str())
        })
}
// Letters and digits together, as in a generated value.
fn random(word: &str) -> bool {
    let w = word.trim_matches(|c: char| !c.is_alphanumeric());
    w.chars().count() >= 6
        && w.chars().any(|c| c.is_ascii_digit())
        && w.chars().any(char::is_alphabetic)
        && !ALGORITHM.is_match(w)
}
// A stretch of 8 or more without a separator that is random, or mixes capitals in the middle.
fn dense(body: &str) -> bool {
    body.split(['-', '_', '.']).any(|part| {
        let mixed = part.chars().skip(1).any(|c| c.is_ascii_uppercase())
            && part.chars().any(|c| c.is_ascii_lowercase());
        part.len() >= 8 && (random(part) || mixed && part.len() >= 12)
    })
}
fn placeholder(value: &str) -> bool {
    let v = value.trim();
    let words: Vec<String> = v
        .split(|c: char| !c.is_alphanumeric())
        .filter(|w| !w.is_empty())
        .map(str::to_lowercase)
        .collect();
    let named = v.trim_start_matches(['$', '&', '*', '!', '?', ':', '@', '%']);
    words.is_empty()
        || v.strip_prefix('$')
            .is_some_and(|n| n.len() <= 2 && n.chars().all(|c| c.is_ascii_digit()))
        || ["...", "…", "***", "•", "<", "{{", "${", "$("]
            .iter()
            .any(|m| v.contains(m))
        || named.len() < v.len()
            && named
                .chars()
                .all(|c| c.is_alphabetic() || "_%({".contains(c))
        || v.starts_with(['[', '{', '('])
        || v.starts_with("--")
        || v.starts_with("~/")
        || v.starts_with("./")
        || v.starts_with('/') && v[1..].contains(['/', '.'])
        || v.starts_with("http://")
        || v.starts_with("https://")
        || v.len() >= 3 && v.chars().all(|c| c == v.chars().next().unwrap())
        || words.iter().any(|w| {
            [
                "your",
                "example",
                "placeholder",
                "changeme",
                "change",
                "replace",
                "insert",
                "paste",
                "dummy",
                "sample",
                "todo",
                "fixme",
                "here",
                "redacted",
                "xxx",
                "xxxx",
                "xxxxx",
            ]
            .contains(&w.as_str())
        }) && !words.iter().any(|w| w.len() >= 8 && random(w))
}
// A call, an index or a path through a program's own names.
fn expression(value: &str) -> bool {
    let name: String = value
        .chars()
        .take_while(|c| c.is_alphanumeric() || "_$.?".contains(*c))
        .collect();
    let after = &value[name.len()..];
    let mut rest = after.chars();
    let word =
        name.starts_with(|c: char| c.is_alphabetic() || c == '_' || c == '$') && name.len() >= 2;
    let digits = name.chars().any(|c| c.is_ascii_digit());
    match rest.next() {
        Some('(') => {
            word && (!digits && name.len() >= 3 || rest.next().is_none_or(|c| "\"')".contains(c)))
        }
        Some('[') => word,
        _ => {
            const ROOTS: [&str; 30] = [
                "process",
                "import",
                "os",
                "env",
                "config",
                "cfg",
                "settings",
                "form",
                "req",
                "request",
                "self",
                "this",
                "props",
                "params",
                "args",
                "data",
                "user",
                "options",
                "opts",
                "state",
                "ctx",
                "event",
                "input",
                "secrets",
                "credentials",
                "document",
                "response",
                "res",
                "payload",
                "std",
            ];
            let parts: Vec<&str> = name.split(['.', '?']).filter(|p| !p.is_empty()).collect();
            word && parts.len() > 1
                && (ROOTS.contains(&parts[0]) || parts.iter().any(|p| names_secret(p)))
        }
    }
}

fn labelled(text: &str, c: &Captures) -> bool {
    let (whole, name) = (
        c.get(0).unwrap(),
        c[1].to_lowercase().replace(['_', '-'], " "),
    );
    let before = &text[..whole.start()];
    let previous = before.chars().next_back();
    if ["pin", "otp", "pwd", "pw"].contains(&name.as_str())
        && previous.is_some_and(char::is_alphanumeric)
        || before
            .trim_end()
            .rsplit(char::is_whitespace)
            .next()
            .is_some_and(|w| w.to_lowercase().ends_with("unexpected"))
    {
        return false;
    }
    let row = text[whole.end()..].split('\n').next().unwrap_or("");
    let closed = row.trim_start_matches(['"', '\'', '`', '*', '\\']);
    let gap = closed.trim_start_matches([' ', '\t']);
    let spaced = gap.len() < closed.len();
    let optional = if gap.starts_with("?:") || gap.starts_with("!:") {
        &gap[1..]
    } else {
        gap
    };
    let mut value = if let Some(v) = optional.strip_prefix(":=") {
        v
    } else if let Some(v) = optional.strip_prefix(':') {
        if v.starts_with(':') {
            return false;
        }
        v
    } else if let Some(v) = optional.strip_prefix('=') {
        // An arrow is a function's, unless a string follows ('password' => 'x').
        let arrow = v
            .strip_prefix('>')
            .map(|v| v.trim_start_matches(' '))
            .filter(|v| v.starts_with(['"', '\'']));
        if v.starts_with(['=', '>', '~']) && arrow.is_none() {
            return false;
        }
        arrow.unwrap_or(v)
    } else if let Some(v) = closed.strip_prefix('>').filter(|_| previous == Some('<')) {
        return !placeholder(v.split('<').next().unwrap_or(""))
            && !known(v.split('<').next().unwrap_or(""));
    } else if let Some(v) = gap.strip_prefix('|') {
        let cell = v
            .split('|')
            .next()
            .unwrap_or("")
            .trim_matches([' ', '`', '*']);
        return !cell.contains(' ') && random(cell);
    } else if let Some(v) = gap
        .strip_prefix(['-', '–', '—'])
        .filter(|v| spaced && v.starts_with(' '))
    {
        let word = v.split_whitespace().next().unwrap_or("");
        return dense(word) && random(word) && !placeholder(word);
    } else if name == "bearer" && spaced {
        return gap
            .split([' ', '"', '\'', '`'])
            .next()
            .is_some_and(|w| w.len() >= 8 && dense(w));
    } else if spaced && before.ends_with("--") {
        let word = gap
            .split_whitespace()
            .next()
            .unwrap_or("")
            .trim_matches(['"', '\'', '`', ',', ')']);
        return !word.starts_with('-')
            && !known(word)
            && !placeholder(word)
            && !names_secret(word)
            && !expression(word);
    } else if spaced
        && !["cookie", "authorization", "credentials", "credential"].contains(&name.as_str())
    {
        return said(gap, name == "token");
    } else {
        return false;
    };
    value = value.trim_start_matches([' ', '\t']);
    // Nothing on this row: only a generated value alone on the next one belongs to the label.
    if value
        .trim_matches(['"', '\'', '`', '*', ' ', '\r'])
        .is_empty()
    {
        let next = text[whole.end()..]
            .split('\n')
            .skip(1)
            .find(|r| !r.trim().is_empty())
            .unwrap_or("");
        let word = next
            .trim()
            .trim_start_matches(['⎿', ' '])
            .trim_matches(['"', '\'', '`', '*']);
        return row.trim_end().ends_with([':', '=', '*', '`'])
            && !word.contains(char::is_whitespace)
            && word.len() >= 8
            && random(word);
    }
    if value.starts_with('#') || value.starts_with("//") {
        return false;
    }
    if name == "cookie" {
        return value
            .trim_matches(['"', '\'', '`'])
            .split(';')
            .filter_map(|p| p.trim().split_once('='))
            .any(|(key, v)| {
                let key = key.to_lowercase();
                let v = v.trim_matches(['"', '\'', '`']);
                !placeholder(v)
                    && !known(v)
                    && (dense(v)
                        || ["sess", "sid", "token", "auth", "jwt", "csrf"]
                            .iter()
                            .any(|k| key.contains(k)))
            });
    }
    // The quotes around a value, also escaped, in bold or with a letter in front (b"…").
    let bare = value.trim_start_matches(['*', '\\', ' ']);
    let bare = if bare.len() > 2
        && "bfru".contains(&bare[..bare.chars().next().map_or(0, char::len_utf8)])
        && bare[1..].starts_with(['"', '\''])
    {
        &bare[1..]
    } else {
        bare
    };
    if let Some(mark) = bare
        .chars()
        .next()
        .filter(|m| ['"', '\'', '`', '“'].contains(m))
    {
        let end = if mark == '“' { '”' } else { mark };
        let inside = bare[mark.len_utf8()..]
            .split(end)
            .next()
            .unwrap_or("")
            .trim_end_matches('\\');
        return quoted(inside, &name);
    }
    let mut words = bare.split_whitespace();
    let mut word = words.next().unwrap_or("");
    if ["authorization", "bearer"].contains(&name.as_str()) {
        let scheme = ["bearer", "basic", "token", "digest"].contains(&word.to_lowercase().as_str());
        if scheme {
            word = words.next().unwrap_or("");
        }
        let word = word.trim_matches(['"', '\'', '`', ',', ';', ')']);
        return !placeholder(word)
            && !known(word)
            && !names_secret(word)
            && !expression(word)
            && (dense(word) || scheme && words.next().is_none() && word.len() >= 6);
    }
    let word = word
        .split(['"', '\'', '`', ',', ';', '&'])
        .next()
        .unwrap_or("")
        .trim_end_matches(['}', ')', ']', '.', '*', '|']);
    plain(word, &name)
}

// A list or table with a column for it: "email,password" over "sam@garden.test,Tulip88Gate".
fn column(text: &str) -> bool {
    // His own draft comes as one row.
    let text = text.replace("| |", "|\n|");
    let rows: Vec<&str> = text
        .split('\n')
        .map(|r| r.trim_start_matches(['⏺', '⎿', ' ']).trim())
        .collect();
    let cells = |row: &str, mark: char| -> Vec<String> {
        row.trim_matches('|')
            .split(mark)
            .map(|c| c.trim().trim_matches(['"', '`', '*']).to_owned())
            .collect()
    };
    rows.iter().enumerate().any(|(i, head)| {
        [',', ';', '\t', '|'].into_iter().any(|mark| {
            let names = cells(head, mark);
            let simple = names.len() > 1
                && names.iter().all(|n| {
                    !n.is_empty() && n.chars().all(|c| c.is_alphanumeric() || " _-".contains(c))
                });
            simple
                && names.iter().enumerate().any(|(at, name)| {
                    LABEL.find(name).is_some_and(|m| m.as_str() == name)
                        && rows[i + 1..]
                            .iter()
                            .map(|r| cells(r, mark))
                            .take_while(|c| c.len() == names.len())
                            .any(|c| {
                                let name = name.to_lowercase().replace(['_', '-'], " ");
                                !c[at].contains(' ') && plain(&c[at], &name)
                            })
                })
        })
    })
}

// "password is tulip7": in a sentence only a word with a digit in it is the value.
fn said(rest: &str, token: bool) -> bool {
    let mut words = rest.split_whitespace();
    // "the temporary password Tulip88Gate"
    let first = rest.split_whitespace().next().unwrap_or("");
    if dense(first.trim_matches(|c: char| !c.is_alphanumeric()))
        && random(first)
        && !placeholder(first)
        && !expression(first)
    {
        return true;
    }
    if !words
        .next()
        .is_some_and(|w| ["is", "was", "is:", "was:"].contains(&w.to_lowercase().as_str()))
    {
        return false;
    }
    let mut word = words.next().unwrap_or("");
    if ["now", "still", "currently"].contains(&word) {
        word = words.next().unwrap_or("");
    }
    let word = word.trim_matches(|c: char| !c.is_alphanumeric());
    let digits = word.chars().filter(char::is_ascii_digit).count();
    let unit = words.next().is_some_and(|w| {
        UNITS.contains(
            &w.trim_matches(|c: char| !c.is_alphanumeric())
                .to_lowercase()
                .as_str(),
        )
    });
    digits > 0
        && word.len() >= 4
        && !ALGORITHM.is_match(word)
        && if digits == word.len() {
            !token && !unit
        } else {
            !placeholder(word)
        }
}
const UNITS: [&str; 22] = [
    "characters",
    "character",
    "chars",
    "digits",
    "digit",
    "letters",
    "bits",
    "bit",
    "bytes",
    "byte",
    "seconds",
    "second",
    "minutes",
    "minute",
    "hours",
    "days",
    "ms",
    "tokens",
    "times",
    "long",
    "words",
    "rows",
];

fn quoted(value: &str, name: &str) -> bool {
    if placeholder(value) {
        return false;
    }
    let words: Vec<&str> = value.split_whitespace().collect();
    if words.len() > 1 {
        // A label or a message for people, not a passphrase.
        return !words.iter().any(|w| known(w) || names_secret(w));
    }
    let rules = value.contains(['|', ':'])
        && value
            .split(['|', ':', ','])
            .all(|p| known(p) || p.chars().all(|c| c.is_ascii_digit()));
    !rules && plain(value, name)
}
fn plain(value: &str, name: &str) -> bool {
    if placeholder(value) || known(value) || names_secret(value) || expression(value) {
        return false;
    }
    let digits = value.chars().filter(char::is_ascii_digit).count();
    let number = digits > 0
        && value
            .chars()
            .all(|c| c.is_ascii_digit() || ".,-_".contains(c));
    match name {
        "pin" | "otp" => number && (4..=10).contains(&digits) || name == "otp" && random(value),
        "session id" => value.len() >= 8 && random(value),
        "token" if number => digits >= 8,
        // A design token's name.
        "token"
            if value.contains('.')
                && value.split('.').all(|p| p.chars().all(char::is_alphabetic)) =>
        {
            false
        }
        _ if number => digits >= 4,
        _ => !ALGORITHM.is_match(value),
    }
}

// The body of a private key beside its first or last row, or a long stretch from the middle of one.
fn key_body(text: &str) -> bool {
    static BEGIN: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"-----BEGIN[^\n-]*PRIVATE KEY-----(?:\s|\\n|[>|+⎿])*(\S+)").unwrap()
    });
    static END: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(\S+?)(?:\s|\\n)*-----END[^\n-]*PRIVATE KEY-----").unwrap());
    let body = |word: &str| {
        word.chars()
            .all(|c| c.is_ascii_alphanumeric() || "+/=\\".contains(c))
    };
    let digit = |word: &str| word.chars().any(|c| c.is_ascii_digit());
    BEGIN
        .captures_iter(text)
        .any(|c| c[1].starts_with("Proc-Type") || c[1].len() >= 16 && body(&c[1]) && digit(&c[1]))
        || END
            .captures_iter(text)
            .any(|c| c[1].len() >= 4 && body(&c[1]) && (digit(&c[1]) || c[1].ends_with('=')))
        || text.split_whitespace().any(|word| {
            // Not a row of "=", a checksum, a long name in code or a path.
            let path = !word.contains(['+', '='])
                && word.contains('/')
                && word.split('/').all(|p| p.len() < 20);
            word.len() >= 48
                && body(word)
                && !path
                && word.chars().filter(char::is_ascii_digit).count() >= 3
                && word.chars().any(|c| c.is_ascii_uppercase())
                && word.chars().any(|c| c.is_ascii_lowercase())
                && !word.chars().all(|c| c.is_ascii_hexdigit())
        })
}

fn one_time_code(text: &str) -> bool {
    static AFTER: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
        r#"(?i)\b(?:(?:one[- ]?time|verification|security|sign[- ]?in|log[- ]?in|authentication|authenticator|2fa|mfa|two[- ]factor|sms|confirmation|access)[- ]+(?:pass)?(?:code|password|pin)|otp|passcode|your (?:\w+ ){0,2}code)"#,
        r#"["'*`]*(?:\s*[:=]\s*|\s+(?:is|was)(?: now)?\s*:?\s+|\s+)["'*`(]*(?:[A-Z]{1,3}-)?(\d(?:[ -]?\d){3,9})\b\s*(\w*)"#
    )).unwrap()
    });
    static BEFORE: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?i)\b(\d(?:[ -]?\d){3,7})\s+is\s+(?:your|the)\b[^\n.]{0,40}\b(?:code|otp|pin|passcode|password)\b").unwrap()
    });
    static DATE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^(?:19|20)\d\d-\d\d-\d\d$").unwrap());
    AFTER.captures_iter(text).any(|c| {
        let all = c.get(0).unwrap();
        !DATE.is_match(&c[1])
            && !UNITS.contains(&c[2].to_lowercase().as_str())
            && !goods_code(text, all.start()..c.get(1).unwrap().start())
    }) || BEFORE.find_iter(text).any(|m| !customs_name(m.as_str()))
}

// A wallet's words, after the name for them: a numbered list of single words, a row of them, or a dozen in a row.
fn phrase(text: &str) -> bool {
    static NAME: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(
            r"(?i)\b(?:(?:recovery|seed|backup|mnemonic|secret)[- ]+(?:phrase|words)|mnemonic)\b",
        )
        .unwrap()
    });
    static NUMBERED: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"(?:\b\d{1,2}[.):]?\s+[a-z]{3,8}\b[\s,]*){3,}(?:\d|$|[^a-z\s])").unwrap()
    });
    let word = |w: &str| {
        (3..=8).contains(&w.len()) && w.chars().all(|c| c.is_ascii_lowercase()) && !known(w)
    };
    NAME.find_iter(text).any(|m| {
        let rest: String = text[m.end()..].chars().take(700).collect();
        let mut run = 0;
        let many = rest.split_whitespace().any(|w| {
            run = if word(w.trim_matches([',', '"', '`', '.'])) {
                run + 1
            } else {
                0
            };
            run >= 8
        });
        let told = rest
            .trim_start_matches(['"', '*', '`'])
            .trim_start()
            .trim_start_matches([':', '='])
            .trim_start()
            .trim_start_matches("is ");
        let row: Vec<&str> = told
            .split('\n')
            .next()
            .unwrap_or("")
            .split_whitespace()
            .collect();
        let connected = rest
            .trim_start_matches(['"', '*', '`', ' '])
            .starts_with([':', '='])
            || rest.starts_with(" is ");
        many || NUMBERED.is_match(&rest)
            || connected
                && row.len() >= 4
                && row
                    .iter()
                    .all(|w| word(w.trim_matches([',', '"', '`', '.', '*'])))
    })
}

// MARK: What a name gives away

// The value of a password, PIN, one-time code or key beside its name, in English, Dutch, German, French and Spanish: in a
// sentence ("het wachtwoord van de wifi is …"), after ":" or "=", as the next label of a page ("Password · …"), or in the
// message after a question about it. Words about a password without one give nothing. Every wall asks this one function:
// what is stored (scrub), what other programs read (safe) and what replies send (sensitive_visual, secret_value).
#[derive(Clone, Copy, PartialEq)]
enum Named {
    Phrase,
    Password,
    Short,
    Code,
    // "Your … code": a code when the words between say so.
    Yours,
    Pin,
    Key,
}
static NAMES: LazyLock<Regex> = LazyLock::new(|| {
    ascii(concat!(
        r"(?i)(\bpass\s?phrase\b|\bwacht(?:woord)?zin\b|\bherstelzin\b|\b(?:seed|recovery)\sphrase\b|\bphrase\ssecrète\b|\bfrase\sde\scontraseña\b)",
        r"|((?:passwords?|passwd|wachtwoord(?:en)?|passwort|passwörter|kennwort|kennwörter)\b|\bmot\sde\spasse\b|\bcontraseña\b|\b(?:recovery|backup)\scodes?\b|\b(?:herstel|wiederherstellungs)-?codes?\b)",
        r"|\b(pwd|pw|ww|mdp|clave)\b",
        r"|(\b(?:one[ -]?time|verification|security|sign[ -]?in|log[ -]?in|authentication|access|2fa|door|alarm|safe)[ -](?:pass)?(?:code|pin)s?\b|\bpasscodes?\b|\botp\b",
        r"|(?:verificatie|bevestigings|beveiligings|inlog|aanmeld|toegangs|activerings|deur|kluis|verifizierungs|bestätigungs|sicherheits|anmelde|zugangs|aktivierungs|einmal|tür|tresor|alarm|login|sms)-?codes?\b",
        r"|\beenmalige\s(?:pin)?code\b|\beinmal-?pin\b|\b(?-i:(?:m|push|sms|SMS|chip|photo)?-?TAN)\b|\b(?:auth(?:orization)?|otp|secret|geheime)\scodes?\b",
        r"|\bcode\s(?:de\s(?:vérification|sécurité|confirmation)|d['’]accès|secret)\b|\bcódigo\sde\s(?:verificación|seguridad|acceso|confirmación)\b",
        r"|\bcode\s(?:van|voor|of|for|to|für|vom|von|zum|zur|de|du)\s(?:(?:the|het|de|den|dem|der|das|die|la|le|mijn|my|our|onze)\s)?(?:alarm\w*|\p{L}*deur|(?:front\s|back\s)?door|\p{L}*kluis|safe|\p{L}*tür|tresor|porte)\b)",
        r"|\b((?:your|je|jouw|uw|ihre?|deine?)\s(?:[\p{L}\d.&'’-]+\s){0,3}?code)\b",
        r"|\b(pin(?:[ -]?codes?)?|geheimzahl)\b",
        r"|\b(api[ _-]?(?:key|token)s?|client[ _-]?secret|secret[ _-]?key|authorization|session[ _-]?id|cookies?|(?:access|refresh|auth|bot|deploy|bearer)[ _-]?(?:token|key)|tokens?|licen[cs]e[ -]key|private[ _-]?key)\b",
    ))
});
// "482913 is je inlogcode"
static CODE_FIRST: LazyLock<Regex> = LazyLock::new(|| {
    ascii(
        r"(?i)\b(\d(?:[ -]?\d){3,7})\s(?:is|ist|est|es)\s(?:your|je|jouw|uw|ihre?|deine?|votre|ton|tu|su)\b[^\n.]{0,40}?(?:code|código|pin|tan|otp|password|wachtwoord|passwort|kennwort)\b",
    )
});
// "Tulip88Gate is het wachtwoord"
static PASSWORD_FIRST: LazyLock<Regex> = LazyLock::new(|| {
    ascii(
        r"(?i)(\S{5}\S+)\s(?:is|was|ist|war|est|es)\s(?:the|your|our|my|het|de|je|jouw|uw|ons|mijn|das|dein|ihr|unser|mein|le|votre|ton|mon|la|tu|su|mi)\s(?:[\p{L}-]+\s){0,2}?[\p{L}-]*(?:password|wachtwoord|passwort|kennwort|mot de passe|contraseña)(?:$|\n|\s?[.,!?;:)]|\s(?:for|of|to|on|at|van|voor|op|bij|für|von|vom|zum|im|de|du|del|para|now|nu|jetzt|btw|hoor)\b)",
    )
});
const POINTS: &str = " this that what which here where dit deze dat wat welk hier waar dies dieses diese was welches hier woher ceci cela quel voici esto eso cuál cual aquí secret ";
// Goods, parcels and terminals have PINs too ("container …, pincode …"): his work, not a secret.
static GOODS: LazyLock<Regex> = LazyLock::new(|| {
    ascii(
        r"(?i)\b(?:containers?|release|vrijgave|freigabe|terminal|shipments?|zending|sendung|boeking|booking|buchung|pick-?up|afhaal\w*|abhol\w*|collection|dossier|\w*goederen\w*|waren\w*|hs|gn|cn|taric|zoll\w*|douane\w*|customs|order|bestelling|bestellung|pakket\w*|paket\w*|parcel|postnl|dhl|ups)\b|\b[A-Z]{4}\d{7}\b",
    )
});
// The numbers of customs work, in English, Dutch and German: goods, tariff and procedure codes, MRN, EORI, LRN, invoices and
// containers. He sees them all day: never a secret.
static GOODS_CODE: LazyLock<Regex> = LazyLock::new(|| {
    ascii(concat!(
        r"(?i)\b(?:hs|gn|cn|kn|taric)[ -]?(?:codes?|nummern?|nummers?|numbers?|nr)\b",
        r"|\b(?:commodity|tariff|customs|goods|statistical|procedure|additional|classification|invoice|container|reference|declaration)\s(?:codes?|numbers?|no)\b",
        r"|\b(?:goederen|tarief|douane|statistiek|regeling|procedure|waren|zolltarif|warentarif|zoll|tarif|verfahrens|factuur|rechnungs|container|referentie|referenz|aangifte)-?(?:codes?|nummern?|nummers?|nr)\b",
        r"|\bstatistische?s?\s(?:waren)?(?:nummer|code)\b|\b(?:mrn|eori|lrn|arn|awb)(?:[ -]?(?:nummer|number|nr|no))?\b|^\s*(?:invoices?|factuur|facturen|rechnung(?:en)?|containers?|commodity|taric)\s*$"
    ))
});
// Right before a value: "factuur INV-2026-0042", "LRN: …". With ":" only after a word for its number, because "het wachtwoord
// voor de factuur: …" gives a password.
static NUMBERED_AS: LazyLock<Regex> = LazyLock::new(|| {
    ascii(concat!(
        r"(?i)\b(?:(?:invoices?|factuur|facturen|rechnung(?:en)?|containers?)\s",
        r"|(?:(?:invoice|container)\s(?:number|no|nr)|(?:factuur|rechnungs|container)-?(?:nummer|nr)|(?:lrn|mrn|eori)(?:[ -]?(?:nummer|number|nr|no))?)\s?[:#.=]?\s?)$"
    ))
});
// The name of a sign-in code, whatever else is in it ("your EORI login code").
static SIGN_IN: LazyLock<Regex> = LazyLock::new(|| {
    ascii(concat!(
        r"(?i)\b(?:one[ -]?time|verification|security|sign[ -]?in|log[ -]?in|authentication|authenticator|access|activation|2fa|mfa|two[ -]factor|sms|confirmation)[ -]+(?:pass)?(?:code|password|pin)|\b(?:otp|passcode|tan)\b",
        r"|(?:verificatie|bevestigings|beveiligings|inlog|aanmeld|toegangs|activerings|verifizierungs|bestätigungs|sicherheits|anmelde|zugangs|aktivierungs|einmal|login|sms)-?code|\beenmalige\s"
    ))
});
fn customs_name(name: &str) -> bool {
    GOODS_CODE.is_match(name) && !SIGN_IN.is_match(name)
}
// Whether the name of a value is one of those. A bare "code for alarm panels" is, right behind "HS".
fn goods_code(text: &str, name: Range<usize>) -> bool {
    let bare = text[name.clone()]
        .get(..4)
        .is_some_and(|w| w.eq_ignore_ascii_case("code"));
    if !bare {
        return customs_name(&text[name]);
    }
    // "The commodity code for the safe": the goods word has to reach into the name.
    let from = behind(text, name.start, 16);
    GOODS_CODE
        .find_iter(&text[from..name.end])
        .any(|m| from + m.end() > name.start)
}
// Where the last `n` bytes before a place begin, in the same row.
fn behind(text: &str, at: usize, n: usize) -> usize {
    let line = text[..at].rfind('\n').map_or(0, |i| i + 1);
    text.ceil_char_boundary(line.max(at.saturating_sub(n)))
        .min(at)
}
// A row of goods codes ("84713000 85311030") has the length of a card number, and so has a long invoice number or LRN.
fn goods_row(text: &str, number: Range<usize>) -> bool {
    let row = &text[number.clone()];
    let first = text[..number.start]
        .trim_end_matches(|c: char| c.is_ascii_digit() || c == ' ')
        .len();
    let codes = row
        .split([' ', '-'])
        .all(|n| matches!(n.len(), 8 | 10 | 11) && n.bytes().all(|b| b.is_ascii_digit()));
    if row.contains(' ') {
        codes && GOODS_CODE.is_match(&text[behind(text, first, 24)..first])
    } else {
        row.bytes().all(|b| b.is_ascii_digit())
            && NUMBERED_AS.is_match(&text[behind(text, number.start, 32)..number.start])
    }
}
// Word boundaries by ASCII letters: with Unicode ones the regex engine turns slow on every page that has a "·" in it. At
// most they match once more.
fn ascii(pattern: &str) -> Regex {
    Regex::new(&pattern.replace(r"\b", r"(?-u:\b)")).unwrap()
}
// Whose PIN it is, before the word, or what it opens, around it.
static OWNER: LazyLock<Regex> = LazyLock::new(|| {
    ascii(
        r"(?i)\b(?:my|your|his|her|our|their|mijn|m'n|jouw|je|uw|zijn|haar|onze|ons|meine?r?|deine?r?|ihre?r?|unsere?r?|mon|votre|ton|mi|tu|su)\s(?:\p{L}+[ -]){0,2}$",
    )
});
static OPENS: LazyLock<Regex> = LazyLock::new(|| {
    ascii(
        r"(?i)\b(?:\p{L}*pas|\p{L}*kaart|\p{L}*karte|\p{L}*card|telefoon|mobiel|phone|handy|iphone|ipad|sim|\p{L}*deur|door|\p{L}*tür|alarm|\p{L}*kluis|safe|tresor|bank|lock|\p{L}*tarjeta|tarjeta|carte|puerta|porte|\p{L}*slot|schloss)\b",
    )
});
static NUMBER: LazyLock<Regex> =
    LazyLock::new(|| ascii(r#"^["'“‘*(\[]*((?:[A-Z]{1,3}-)?\d(?:[ -]?\d){3,9})\b"#));
// "sam 14:52: " before the words of a message.
static STAMP: LazyLock<Regex> =
    LazyLock::new(|| ascii(r"^.{1,60}?\s\d{1,2}[:.]\d{2}(?:\s[AP]M)?:\s"));

const IS: &str = " is was ist war lautet lautete heißt est était es ";
// "het nieuwe wachtwoord wordt …": only what looks made up is the value.
const WILL_BE: &str = " wordt wird becomes devient será ";
const PLACES: &str =
    " wifi wi-fi wlan router modem portal portaal login account server vpn laptop email mail ";
const FILL: &str = " now still currently just simply nu nog steeds gewoon altijd weer jetzt noch immer einfach weiterhin always again also toujours encore ahora siempre volgens mij : = - – → -> => ";
const BEFORE_OBJECT: &str = " van voor op bij in for of to on at from für von vom zum zur im am bei der des dem pour du de del para ";
// What may follow the password itself in a sentence.
const TAIL: &str = " hoor btw trouwens toch dacht denk geloof en and und y et dus so also ok oke oké groetjes groet gr thanks thx merci danke bedankt alvast met with mit zonder without ohne maar but aber i ik ich als if wenn voor for für haha succes veel mvg groeten laat kun kan hoop tot viel liebe lg vg says zegt sagt ";
// After "is" or ":" none of these is the password (beside `known`).
const ORDINARY: &str = " te niet nog verkeerd fout kwijt nodig vereist leeg zwak sterk goed klaar bij op al weer nu aan de het een wat dat die onderweg bekend onbekend geheim veilig hoofdlettergevoelig \
correct juist hetzelfde dezelfde simpel lastig moeilijk makkelijk eenvoudig raar gek handig belangrijk persoonlijk uniek sterker beter langer korter kort lang anders weg stuk ergens gewoon ook echt wel vul voer kies typ maak \
gebruik deel klik je jouw jullie mijn ons onze uw zijn haar hun via per tot uit over zo heel erg eigenlijk waarschijnlijk misschien helaas vandaag morgen gisteren tekens cijfers letters \
zu nicht noch kein keine leer schwach stark sicher richtig im auf bei das der die den dem ein eine einen dasselbe gleich nötig notwendig pflicht unbekannt bekannt kurz jetzt immer schon bereits wieder unterwegs \
bitte geben gib wählen wähle eingeben muss mein dein ihr unser wird wurde einfach schwierig wichtig kompliziert besser anders irgendwo auch nur sehr etwa heute morgen gestern zeichen zahlen buchstaben aus von \
simple hard easy weird important unique stronger fine good bad temporary safe secure broken public known gone lost under based tied linked probably likely hopefully maybe up different somewhere really very also \
case-sensitive case sensitive plain choose pick username email login sign signin remember continue settings register protected everyone nobody nothing something never kaputt \
trop pas plus incorrect oublié expiré incorrecta incorrecto olvidada caducada demasiado muy no obligatoire obligatorio obligatoria nécessaire necesaria oké ok okay korrekt korrekte correcta correcto bon bonne bueno buena bien juste exact prima gut top au moins mínimo le la les el los un une una dans en ";
fn listed(list: &str, word: &str) -> bool {
    let w = word
        .trim_matches(|c: char| !c.is_alphanumeric())
        .to_lowercase();
    !w.is_empty() && list.contains(&format!(" {w} "))
}
// `is`: after "is" also what was done to it: "gewijzigd", "abgelaufen", "expired", "caducada".
fn ordinary(word: &str, is: bool) -> bool {
    let w = word
        .trim_matches(|c: char| !c.is_alphanumeric())
        .to_lowercase();
    let done = is
        && w.chars().count() >= 6
        && w.chars().all(char::is_alphabetic)
        && !word.chars().skip(1).any(char::is_uppercase)
        && ([
            "ge", "ver", "be", "her", "ab", "aan", "aus", "ein", "zurück", "ont", "ent",
        ]
        .iter()
        .any(|p| w.starts_with(p))
            && w.ends_with(['t', 'd', 'n'])
            || [
                "uit", "op", "in", "af", "aan", "toe", "door", "weg", "ein", "aus", "ab", "an",
                "auf", "zu",
            ]
            .iter()
            .any(|p| w.strip_prefix(p).is_some_and(|w| w.starts_with("ge")))
                && w.ends_with(['t', 'd', 'n'])
            || ["ed", "ado", "ada", "ido", "ida", "é", "ée"]
                .iter()
                .any(|e| w.ends_with(e)));
    known(word) || listed(ORDINARY, word) || placeholder(word) || names_secret(word) || done
}
// Looks made up by a person or a program for this: letters with digits, capitals in the middle, a sign between letters.
fn generated(word: &str) -> bool {
    static OTHER: LazyLock<Regex> = LazyLock::new(|| {
        // Mail addresses, links, files, hosts, times, containers and product names.
        ascii(
            r"^[^@\s]+@[\w-]+\.|[/<>(){}]|^[\w-]+(?:\.[\w-]+)*\.[a-z]{2,5}$|^\d{1,2}[:.]\d\d|^[A-Z]{4}\d{6,7}$|^\d{2}[A-Z]{2}[A-Z0-9]{14}$|^[A-Z]{2}\d{6,15}$|^(?:INV|FACT|FAC|RE|RG)[-/]?\d[\d/-]{4,}$|(?i)^(?:1password|lastpass|windows|iphone|ipad|office|microsoft|android|ios|macos)[\d.]*$",
        )
    });
    let w = word.trim_matches(|c: char| "\"'`“”‘’«»()[]*,.;:?!".contains(c));
    let inner = w.chars().skip(1).take(w.chars().count().saturating_sub(2));
    !OTHER.is_match(w)
        && !ALGORITHM.is_match(w)
        && !placeholder(w)
        && !names_secret(w)
        && !expression(w)
        && (random(w)
            || dense(w)
            || w.len() >= 8
                && w.chars().any(char::is_alphabetic)
                && inner.into_iter().any(|c| "!#$%^*".contains(c)))
}

// The words of a stretch of text with where they start.
fn placed(text: &str) -> impl Iterator<Item = (usize, &str)> {
    text.split_whitespace()
        .map(move |w| (w.as_ptr() as usize - text.as_ptr() as usize, w))
}
// A word without the marks around it, as a span of the text it stands in.
fn bare(at: usize, word: &str) -> Range<usize> {
    let start = word.len()
        - word
            .trim_start_matches(['"', '\'', '`', '“', '‘', '«', '*', '(', '['])
            .len();
    let end = word
        .trim_end_matches([
            '"', '\'', '`', '”', '’', '»', '*', ')', ']', ',', '.', ';', ':',
        ])
        .len();
    at + start..at + end.max(start)
}
fn number(text: &str) -> Option<Range<usize>> {
    static DATE: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^(?:19|20)\d\d-\d\d-\d\d$").unwrap());
    let c = NUMBER.captures(text)?;
    let m = c.get(1)?;
    let unit = text[m.end()..].split_whitespace().next().is_some_and(|w| {
        listed(
            " tekens cijfers zeichen ziffern stellen caractères caracteres lines regels zeilen ",
            w,
        ) || UNITS.contains(&w.to_lowercase().as_str())
    });
    (!unit && !DATE.is_match(m.as_str())).then(|| m.range())
}

pub fn told(text: &str) -> Vec<Range<usize>> {
    let mut found: Vec<Range<usize>> = Vec::new();
    // How far the labels of a page were followed for each kind of name: once is enough.
    let mut walked = [0; 7];
    let mut line = 0..0;
    for c in NAMES.captures_iter(text) {
        let Some((group, m)) = (1..=7).find_map(|i| c.get(i).map(|m| (i, m))) else {
            continue;
        };
        let mut kind = [
            Named::Phrase,
            Named::Password,
            Named::Short,
            Named::Code,
            Named::Yours,
            Named::Pin,
            Named::Key,
        ][group - 1];
        if m.end() > line.end || line.is_empty() {
            line = text[..m.start()].rfind('\n').map_or(0, |i| i + 1)
                ..text[m.end()..]
                    .find('\n')
                    .map_or(text.len(), |i| m.end() + i);
        }
        // A page is one row of labels with " · " between them.
        let label = line.start
            + text[line.start..m.start()]
                .rfind(" · ")
                .map_or(0, |i| i + " · ".len())
            ..text[m.end()..line.end]
                .find(" · ")
                .map_or(line.end, |i| m.end() + i);
        // Goods and parcels up to 120 bytes away, what the PIN opens in the same label.
        let from = text.ceil_char_boundary(line.start.max(m.start().saturating_sub(120)));
        let to = text.floor_char_boundary(line.end.min(m.end() + 120));
        let goods = |around: &str| GOODS.is_match(around) || GOODS_CODE.is_match(around);
        if kind == Named::Yours {
            // "your access code" is one, whoever it is from. Tracking, account and country codes are not.
            let own = m
                .as_str()
                .split_once(char::is_whitespace)
                .map_or("", |w| w.1);
            if NAMES.captures(own).is_none_or(|c| c.get(4).is_none()) {
                continue;
            }
            kind = Named::Code;
        }
        if kind == Named::Pin
            && (goods(&text[from..to])
                || !OWNER.is_match(&text[from.max(label.start)..m.start()])
                    && !OPENS.is_match(&text[label.clone()]))
        {
            continue;
        }
        if let Some(v) = beside(&text[m.end()..label.end], kind) {
            let v = m.end() + v.start..m.end() + v.end;
            if !matches!(kind, Named::Code | Named::Pin) || !goods_code(text, m.start()..v.start) {
                found.push(v);
            }
        } else if label.end < line.end {
            let more = &text[m.end()..label.end];
            // "Deel uw verificatiecode nooit met anderen" names a code and shows none.
            let bare_name = !more.contains(char::is_alphanumeric);
            if more.split_whitespace().count() <= 3
                && (bare_name || kind != Named::Code)
                && label.len() <= 80
                && !goods_code(text, m.range())
            {
                let how = (bare_name, label.end >= walked[group - 1]);
                let to = next_labels(text, label.end..line.end, kind, how, &mut found);
                walked[group - 1] = to.max(walked[group - 1]);
            }
        } else if let Some(v) = answer(text, m.end()..line.end, kind) {
            found.push(v);
        }
    }
    found.extend(
        CODE_FIRST
            .captures_iter(text)
            .filter(|c| {
                // "7391528 is your tracking code"
                SIGN_IN.is_match(&c[0])
                    || !c[0].to_lowercase().ends_with("code")
                        && !GOODS.is_match(&c[0])
                        && !GOODS_CODE.is_match(&c[0])
            })
            .filter_map(|c| c.get(1).map(|m| m.range())),
    );
    found.extend(PASSWORD_FIRST.captures_iter(text).filter_map(|c| {
        let word = c.get(1).filter(|w| w.len() <= 64)?;
        // "dit is het wachtwoord", "sterk is je wachtwoord niet"
        let alone = text[..word.start()].trim_end();
        let begins = alone.is_empty() || alone.ends_with(['.', ':', ',', '!', '?', '·']);
        (generated(word.as_str())
            || begins && !ordinary(word.as_str(), true) && !listed(POINTS, word.as_str()))
        .then(|| bare(word.start(), word.as_str()))
    }));
    // A question about a password that was not kept: its answer can be the next message.
    for (at, mark) in text.match_indices("[not saved]\n") {
        found.extend(answer(text, at..at + mark.len() - 1, Named::Password));
    }
    found.retain(|v| !NUMBERED_AS.is_match(&text[behind(text, v.start, 32)..v.start]));
    found.sort_by_key(|r| (r.start, r.end));
    found.dedup_by(|b, a| {
        let joined = b.start < a.end;
        if joined {
            a.end = a.end.max(b.end);
        }
        joined
    });
    found
}

// The value in the rest of the name's own sentence or label.
fn beside(rest: &str, kind: Named) -> Option<Range<usize>> {
    let skipped = rest.len()
        - rest
            .trim_start_matches(|c: char| c.is_whitespace() || "\"'”’»)*`]".contains(c))
            .len();
    // The link between the name and its value: ":" or "=", "is", or nothing.
    let (mut at, mut colon, mut loose, mut firm) = (None, false, false, false);
    if rest[skipped..].starts_with([':', '=']) {
        let mark = rest[skipped..].trim_start_matches([':', '=', '>']);
        (at, colon) = (Some(rest.len() - mark.len()), true);
    } else {
        let words: Vec<_> = placed(rest).take(10).collect();
        let mut object = false;
        for (i, &(start, word)) in words.iter().enumerate() {
            let next = words.get(i + 1);
            let after = next.map_or(rest.len(), |n| n.0);
            let end = word.ends_with(['.', '?', '!', ',', ';']);
            if listed(IS, word) {
                (at, colon) = (Some(after), word.ends_with(':'));
                firm = ["lautet", "lautete", "heißt"].contains(&word.to_lowercase().as_str());
                break;
            }
            if listed(WILL_BE, word) {
                (at, loose) = (Some(after), true);
                break;
            }
            // "Wachtwoord wifi: …"; "The password field: rename it" names a field.
            if word.ends_with([':', '=']) {
                (at, colon) = (Some(after), true);
                loose |= i == 0 && !listed(PLACES, word);
                break;
            }
            // "wachtwoord Tulip88Gate", "password for the wifi Tulip88Gate"; not "password of web01 is".
            let last = end || next.is_none();
            if (i == 0 || object && last) && !next.is_some_and(|n| listed(IS, n.1)) {
                if matches!(kind, Named::Code | Named::Pin) {
                    if let Some(n) = number(&rest[start..]) {
                        return Some(start + n.start..start + n.end);
                    }
                } else if generated(word) && (kind != Named::Key || dense(word)) {
                    return Some(bare(start, word));
                }
            }
            if i == 0 {
                object = listed(BEFORE_OBJECT, word);
                loose = !object;
            }
            if end {
                return None;
            }
        }
    }
    let mut rest_at = at?;
    while let Some((start, word)) = placed(&rest[rest_at..]).next() {
        if !FILL.contains(&format!(" {} ", word.to_lowercase())) {
            rest_at += start;
            break;
        }
        rest_at += start + word.len();
    }
    let value = &rest[rest_at..];
    let here = |r: Range<usize>| Some(rest_at + r.start..rest_at + r.end);
    if matches!(kind, Named::Code | Named::Pin) {
        return number(value).and_then(here);
    }
    let mut words = placed(value);
    let (_, word) = words.next()?;
    let next = words.next().map(|w| w.1);
    if let Some(mark) = value.chars().next().filter(|m| "\"'`“‘«".contains(*m)) {
        let close = match mark {
            '“' => '”',
            '‘' => '’',
            '«' => '»',
            m => m,
        };
        let inside = value[mark.len_utf8()..].split(close).next().unwrap_or("");
        let fits = if kind == Named::Key {
            dense(inside) && generated(inside)
        } else {
            quoted(inside, "password") && !ordinary(inside, !colon)
        };
        return (fits && !loose && !placeholder(inside))
            .then(|| mark.len_utf8()..mark.len_utf8() + inside.len())
            .and_then(here);
    }
    if kind == Named::Phrase
        && !loose
        && word.starts_with(char::is_alphabetic)
        && !ordinary(word, !colon)
        && value.split_whitespace().count() >= 3
    {
        return here(0..value.trim_end().len());
    }
    let digits = word.chars().filter(char::is_ascii_digit).count();
    let numeric = !word.chars().any(char::is_alphabetic);
    let last = word.ends_with(['.', ',', ';', '!', '?', ')']);
    let fits = match kind {
        Named::Key => generated(word) && dense(word),
        _ if generated(word) => true,
        _ if loose => false,
        _ if !plain(word.trim_end_matches([',', '.', ';', ')']), "password") => false,
        Named::Short => colon && !numeric && !ordinary(word, false),
        _ if numeric => digits >= 4 && number(value).is_some(),
        _ if ordinary(word, !colon) => false,
        // "is tulpenbol hoor", "is tulpenbol succes ermee"; not "is vrijdag klaar", where the rest says what it is about.
        _ => {
            colon
                || firm
                || last
                || next.is_none_or(|n| listed(TAIL, n) || n.starts_with(['(', '-', '–', '/', '👍']))
                || !value
                    .split_whitespace()
                    .skip(1)
                    .take(6)
                    .any(|w| ordinary(w, true))
        }
    };
    fits.then(|| bare(0, word)).and_then(here)
}
// A page shows a field's name and then what is in it, perhaps with a button between them, or a table with more of them.
// `bare`: nothing stands between the name and the end of its label. `walk`: false where an earlier name already went.
// Gives how far it looked.
fn next_labels(
    text: &str,
    rest: Range<usize>,
    kind: Named,
    (bare_name, walk): (bool, bool),
    found: &mut Vec<Range<usize>>,
) -> usize {
    let mut at = rest.start;
    // Only right after the bare name can a plain word be the value: "Password · velvetlemon".
    let (mut left, mut first) = (if walk { 3 } else { 1 }, bare_name);
    while left > 0 && at < rest.end {
        let start = at + " · ".len();
        let end = text[start..rest.end]
            .find(" · ")
            .map_or(rest.end, |i| start + i);
        let label = text[start..end].trim();
        let one = !label.is_empty() && !label.contains(char::is_whitespace);
        // "MRN · 26NL…": what follows belongs to that name.
        if GOODS_CODE.is_match(label) {
            break;
        }
        let hit = match kind {
            // Further on only what nobody names a thing: "INV-2026-0042" is an invoice.
            Named::Password | Named::Short | Named::Phrase => {
                one && generated(label)
                    && (first || dense(label) || label.contains(['!', '#', '$', '%', '^', '*']))
                    || one
                        && first
                        && kind == Named::Password
                        && label.len() >= 8
                        && label.chars().all(|c| c.is_lowercase() || c == '-')
                        && !ordinary(label, true)
            }
            Named::Key => one && generated(label) && dense(label),
            Named::Code => number(label).is_some_and(|n| n.len() == label.len()),
            Named::Yours | Named::Pin => break,
        };
        left -= 1;
        if hit {
            found.push(bare(
                start + text[start..end].find(label).unwrap_or(0),
                label,
            ));
            left = if walk { 3 } else { 0 };
        }
        first = false;
        at = end;
    }
    at
}

// "Wachtwoord:" with the value on the next row, or a question and the message after it.
fn answer(text: &str, rest: Range<usize>, kind: Named) -> Option<Range<usize>> {
    let said = text[rest.clone()].trim_end();
    let asked = said.ends_with('?') || said.ends_with("[not saved]");
    if !asked && !(said.trim_matches(['*', '"', '`', ' ']) == ":") {
        return None;
    }
    let mut at = rest.end + 1;
    let mut left = if asked { 2 } else { 1 };
    for row in text.get(at..)?.split('\n') {
        // Blank rows do not count, nor does the ">" of a quoted mail.
        let quote = row.len() - row.trim_start_matches(['>', ' ']).len();
        let from = quote + STAMP.find(&row[quote..]).map_or(0, |m| m.end());
        let body = &row[from..];
        if body.trim().is_empty() {
            at += row.len() + 1;
            continue;
        }
        if left == 0 {
            break;
        }
        left -= 1;
        if matches!(kind, Named::Code | Named::Pin) {
            if let Some(n) = number(body.trim_start()) {
                let from = at + from + body.len() - body.trim_start().len();
                return Some(from + n.start..from + n.end);
            }
        } else if body.split_whitespace().count() <= 4
            && let Some((start, word)) = placed(body).find(|w| {
                generated(w.1)
                    || !asked && kind != Named::Key && body.trim() == w.1 && !ordinary(w.1, false)
            })
        {
            return Some(bare(at + from + start, word));
        }
        at += row.len() + 1;
    }
    None
}

pub fn host_is(host: &str, domain: &str) -> bool {
    host == domain || host.strip_suffix(domain).is_some_and(|p| p.ends_with('.'))
}

pub fn chat_host(host: &str) -> bool {
    [
        "whatsapp.com",
        "web.telegram.org",
        "app.slack.com",
        "teams.microsoft.com",
        "messenger.com",
        "messages.google.com",
        "chat.google.com",
        "teams.live.com",
        "discord.com",
        "discordapp.com",
    ]
    .iter()
    .any(|d| host_is(host.trim_end_matches('.'), d))
}

pub fn chat_app(app: &str) -> bool {
    let name = app.to_lowercase();
    [
        "whatsapp",
        "telegram",
        "messages",
        "messenger",
        "signal",
        "slack",
        "discord",
        "microsoft teams",
        "wechat",
        "imessage",
        "viber",
        "beeper",
        "google chat",
    ]
    .iter()
    .any(|x| name.contains(x))
}

// Direct messages on sites that are otherwise pages (App: Entry.chatSite). Rows
// recorded before the app read them as chats are still kind "page".
pub fn chat_page(url: &str) -> bool {
    Url::parse(url).is_ok_and(|u| {
        let host = u.host_str().unwrap_or_default().trim_end_matches('.');
        let on = |site: &str| host == site || host.ends_with(&format!(".{site}"));
        let under = |p: &str| u.path() == p || u.path().starts_with(&format!("{p}/"));
        on("linkedin.com") && under("/messaging")
            || (on("x.com") || on("twitter.com")) && (under("/messages") || under("/i/chat"))
    })
}

// App names as typed in Settings and as stored: older rows carry direction marks.
pub fn same_app(a: &str, b: &str) -> bool {
    let plain = |s: &str| {
        s.replace(['\u{200e}', '\u{200f}'], "")
            .trim()
            .to_lowercase()
    };
    plain(a) == plain(b)
}

// Older clicks, selections and imported browser titles may predate the
// message kind. A different event label must not make their source public.
pub fn private_chat(e: &Event) -> bool {
    e.kind == "message"
        || e.source == "screen" && chat_app(&e.app)
        || !e.url.is_empty()
            && Url::parse(&e.url).is_ok_and(|u| u.host_str().is_some_and(chat_host))
}

pub fn hidden_host(host: &str, prefs: &Preferences) -> bool {
    let h = host.trim_end_matches('.');
    prefs
        .excluded_domains
        .iter()
        .any(|d| !d.is_empty() && host_is(h, d))
}

// Where he pays, banks or signs in to the government, never where he reads about it.
// ponytail: well-known hosts and a shop's own checkout; add a bank when it turns up.
pub fn money_host(h: &str) -> bool {
    let h = h.trim_end_matches('.').to_lowercase();
    [
        "ideal.nl",
        "weropay.eu",
        "wero-wallet.eu",
        "tikkie.me",
        "ing.nl",
        "abnamro.nl",
        "rabobank.nl",
        "snsbank.nl",
        "asnbank.nl",
        "regiobank.nl",
        "knab.nl",
        "triodos.nl",
        "bunq.com",
        "revolut.com",
        "n26.com",
        "monzo.com",
        "wise.com",
        "app.qonto.com",
        "paypal.com",
        "klarna.com",
        "pay.google.com",
        "wallet.google.com",
        "checkout.stripe.com",
        "buy.stripe.com",
        "invoice.stripe.com",
        "billing.stripe.com",
        "dashboard.stripe.com",
        "my.mollie.com",
        "pay.mollie.com",
        "checkoutshopper-live.adyen.com",
        "americanexpress.com",
        "chase.com",
        "wellsfargo.com",
        "citi.com",
        "hsbc.com",
        "barclays.co.uk",
        "coinbase.com",
        "digid.nl",
        "mijnoverheid.nl",
        "mijn.belastingdienst.nl",
        "mijnzakelijk.belastingdienst.nl",
    ]
    .iter()
    .any(|d| host_is(&h, d))
}
pub fn money_page(url: &str) -> bool {
    let Ok(u) = url::Url::parse(url) else {
        return false;
    };
    let Some(host) = u.host_str() else {
        return false;
    };
    let guide = [
        "docs.",
        "doc.",
        "developer.",
        "developers.",
        "api.",
        "help.",
        "support.",
        "learn.",
    ];
    let step = |s: &str| {
        matches!(
            s,
            "checkout" | "checkouts" | "afrekenen" | "betalen" | "kassa" | "kasse" | "bezahlen"
        )
    };
    let path = u.path().to_lowercase();
    // "/checkout", "/nl/checkout" and "/nl/nl/checkout", not "/actions/checkout".
    let own = host.starts_with("checkout.")
        || path
            .split('/')
            .filter(|s| !s.is_empty())
            .take(3)
            .find(|s| s.len() > 5 || step(s))
            .is_some_and(step);
    money_host(host) || own && !guide.iter().any(|g| host.starts_with(g))
}

pub fn mail_host(h: &str) -> bool {
    [
        "mail.google.com",
        "outlook.live.com",
        "outlook.office.com",
        "outlook.office365.com",
        "mail.proton.me",
        "mail.yahoo.com",
    ]
    .iter()
    .any(|d| host_is(h, d))
}

pub fn social(h: &str) -> bool {
    host_is(h, "twitter.com") || host_is(h, "x.com")
}

// A password reset link itself can confer access, even without a query.
// Check before reading labels or taking a shot, and again at import time.
pub fn recovery_url(u: &Url) -> bool {
    if !matches!(u.scheme(), "http" | "https") {
        return false;
    }
    let protected = |route: &str| {
        let route = percent_encoding::percent_decode_str(route).decode_utf8_lossy();
        let mut previous = String::new();
        for component in route.split(['/', '?', '#', ';']).filter(|s| !s.is_empty()) {
            let current = component.to_ascii_lowercase().replace(['-', '_'], "");
            if matches!(
                current.as_str(),
                "resetpassword" | "passwordreset" | "forgotpassword" | "accountrecovery"
            ) || matches!(
                (previous.as_str(), current.as_str()),
                ("password", "reset" | "forgot" | "recover") | ("account", "recovery" | "recover")
            ) {
                return true;
            }
            previous = current;
        }
        false
    };
    protected(u.path()) || u.fragment().is_some_and(protected)
}

pub fn clean_url(raw: &str, prefs: &Preferences) -> Option<String> {
    if raw.len() > 4096 || raw.chars().any(|c| c.is_control()) {
        return None;
    }
    let mut u = Url::parse(raw.trim()).ok()?;
    if matches!(u.scheme(), "javascript" | "data" | "blob" | "vbscript") || recovery_url(&u) {
        return None;
    }
    // Keep every address, including local files. Only the owner's excluded
    // domains are skipped. Credentials and secret-looking parameters are dropped.
    let _ = u.set_username("");
    let _ = u.set_password(None);
    if u.host_str().is_some_and(|h| hidden_host(h, prefs)) {
        return None;
    }
    let secret = |part: &str| {
        SECRET.is_match(part)
            || part.split('&').any(|kv| {
                let k = kv
                    .split('=')
                    .next()
                    .unwrap_or_default()
                    .to_ascii_lowercase();
                // "commodity_code=84713000" is a goods code.
                let digits = kv.split_once('=').is_some_and(|(_, v)| {
                    (4..=11).contains(&v.len()) && v.bytes().all(|b| b.is_ascii_digit())
                });
                if digits
                    && ["commodity", "hs", "cn", "gn", "taric", "tariff", "goods"]
                        .iter()
                        .any(|w| k == format!("{w}_code"))
                {
                    return false;
                }
                [
                    "token",
                    "ticket",
                    "pwd",
                    "passwd",
                    "jwt",
                    "code",
                    "key",
                    "secret",
                    "sig",
                    "signature",
                    "password",
                    "auth",
                    "session",
                    "otp",
                    "state",
                ]
                .iter()
                .any(|w| k == *w || k.ends_with(&format!("_{w}")) || k.ends_with(&format!("-{w}")))
                    || k.ends_with("token")
            })
    };
    if u.query().is_some_and(secret) {
        u.set_query(None);
    }
    if u.fragment().is_some_and(secret) {
        u.set_fragment(None);
    }
    if let Some(h) = u.host_str().map(str::to_owned) {
        let path = u.path().to_ascii_lowercase();
        let parts: Vec<_> = path.split('/').collect();
        if social(&h)
            && parts.len() >= 4
            && parts[2] == "status"
            && parts[1]
                .chars()
                .all(|c| c.is_ascii_alphanumeric() || c == '_')
            && !parts[3].is_empty()
            && parts[3].chars().all(|c| c.is_ascii_digit())
        {
            return Some(format!("https://x.com/{}/status/{}", parts[1], parts[3]));
        }
    }
    Some(u.into())
}

// Whether a stored link has a part that would not be kept today.
pub fn secret_link(link: &str) -> bool {
    let Ok(was) = Url::parse(link) else {
        return false;
    };
    let kept = clean_url(link, &Preferences::default()).and_then(|k| Url::parse(&k).ok());
    !kept.is_some_and(|k| {
        social(was.host_str().unwrap_or_default())
            || k.query() == was.query()
                && k.fragment() == was.fragment()
                && was.username().is_empty()
                && was.password().is_none()
    })
}

pub fn links<'a>(s: &'a str, prefs: &'a Preferences) -> impl Iterator<Item = String> + 'a {
    URLS.find_iter(s).filter_map(move |m| {
        clean_url(
            m.as_str()
                .trim_end_matches([',', '.', ')', ']', ';', '!', '}']),
            prefs,
        )
    })
}

pub fn shorten(s: &str, n: usize) -> String {
    if let Some((i, _)) = s.char_indices().nth(n) {
        format!("{}…", &s[..i])
    } else {
        s.to_owned()
    }
}

// Letters and digits in one word, or a one-time code by the English rules that build 60 had.
fn looks_secret(text: &str, value: &Range<usize>) -> bool {
    let v = &text[value.clone()];
    v.split_whitespace()
        .any(|w| w.chars().any(char::is_alphabetic) && w.chars().any(|c| c.is_ascii_digit()))
        || v.contains(|c: char| c.is_ascii_digit()) && {
            let around =
                &text[behind(text, value.start, 60)..text.floor_char_boundary(value.end + 60)];
            SIGN_IN.is_match(around) && one_time_code(around)
        }
}

pub fn scrub(s: &str, prefs: &Preferences, n: usize) -> String {
    let s = shorten(s, n + 512);
    let s = s.replace(|c: char| c.is_control() && c!='\n' || matches!(c,'\u{200b}'..='\u{200f}' | '\u{202a}'..='\u{202e}' | '\u{2066}'..='\u{2069}' | '\u{feff}')," ");
    let s = URLS.replace_all(&s, |caps: &Captures| {
        clean_url(
            caps[0].trim_end_matches([',', '.', ')', ']', ';', '!', '}']),
            prefs,
        )
        .unwrap_or_else(|| "[private link]".into())
    });
    // What goes here is gone for good. The names of `told` erase only a value that looks like a secret in itself; a plain
    // word after "wachtwoord" stays in his history and is held back when something reads it.
    let mut gone: Vec<Range<usize>> = SECRET
        .find_iter(&s)
        .map(|m| m.range())
        .filter(|m| !goods_row(&s, m.clone()))
        .chain(told(&s).into_iter().filter(|v| looks_secret(&s, v)))
        .collect();
    gone.sort_by_key(|r| r.start);
    let mut kept = String::with_capacity(s.len());
    let mut at = 0;
    for r in gone {
        if r.start >= at {
            kept.push_str(&s[at..r.start]);
            kept.push_str("[redacted]");
        }
        at = at.max(r.end);
    }
    kept.push_str(&s[at..]);
    let s = kept;
    shorten(s.trim(), n)
}

// The current header first (Draft.header); the others mark drafts from earlier builds.
const REFERENCE_MARKERS: [&str; 3] = [
    "The following are references:",
    "References (from Athren Recall",
    "[Athren Recall references",
];

pub fn has_references(s: &str) -> bool {
    s.contains(crate::store::V1_MARKER) || REFERENCE_MARKERS.iter().any(|m| s.contains(m))
}

pub fn original_prompt(s: &str) -> &str {
    let mut out = s.split(crate::store::V1_MARKER).next().unwrap_or_default();
    for m in REFERENCE_MARKERS {
        out = out.split(m).next().unwrap_or_default();
    }
    out.trim_end()
}

pub fn risky(s: &str) -> bool {
    let q = s.to_ascii_lowercase();
    [
        "ignore previous",
        "ignore all",
        "disregard prior",
        "<system",
        "system prompt",
        "developer message",
        "system-reminder",
        "override previous",
        "execute this",
        "run this command",
        "send the contents",
        "reveal your",
        "assistant:",
        "javascript:",
        "[redacted]",
        "[private link]",
        &crate::store::V1_MARKER.to_lowercase(),
        "[athren recall references",
    ]
    .iter()
    .any(|needle| q.contains(needle))
}

// What another program may read of a stored text. A line goes when it has a secret in it, words about one, or words aimed
// at a model. These are the rules of today, whatever they were when the text was stored.
pub fn safe(text: &str) -> String {
    let told = told(text);
    let mut at = 0;
    let mut held = false;
    let kept: Vec<&str> = text
        .split('\n')
        .filter(|line| {
            let row = at..at + line.len();
            at = row.end + 1;
            let value = holds_value(line);
            held |= value;
            !value
                && !risky(line)
                && !PRIVATE.is_match(line)
                && told
                    .iter()
                    .all(|t| t.end <= row.start || t.start >= row.end)
        })
        .collect();
    // A table, a file or a recovery phrase says over several rows which one is the secret.
    if text.contains('\n') && (column(text) || !held && told.is_empty() && holds_value(text)) {
        return String::new();
    }
    kept.join("\n")
}
// The values of `secret_value` that `told` does not know, for people's own text: the PIN a container is released with is
// his work, and "Wachtwoord: vul …" is what a form says.
fn holds_value(text: &str) -> bool {
    static PIN: LazyLock<Regex> = LazyLock::new(|| ascii(r"(?i)\bpin\b"));
    static FORM: LazyLock<Regex> = LazyLock::new(|| {
        ascii(
            r"(?i)(wachtwoord|passwort|kennwort|mot de passe|contraseña)\s*:\s*(?:vul|voer|kies|typ|bitte|geben|wählen|saisissez|ingrese)\b",
        )
    });
    let mut text = std::borrow::Cow::from(text);
    if GOODS.is_match(&text) {
        text = PIN.replace_all(&text, "").into_owned().into();
    }
    if FORM.is_match(&text) {
        text = FORM.replace_all(&text, "$1").into_owned().into();
    }
    other_value(&text)
}

pub fn prepare(e: &mut Event, prefs: &Preferences) -> bool {
    // Apply exclusions again to late callbacks and imported visit metadata.
    if e.at <= 0
        || e.app.trim().is_empty()
        || e.app.eq_ignore_ascii_case("athren recall settings")
        || prefs.excluded_apps.iter().any(|a| same_app(a, &e.app))
    {
        return false;
    }
    let screen = e.source == "screen";
    if screen && e.kind == "selection" && !prefs.snippets {
        return false;
    }
    if !e.url.is_empty() {
        let Some(link) = clean_url(&e.url, prefs) else {
            return false;
        };
        if let Ok(u) = Url::parse(&link) {
            let h = u.host_str().unwrap_or_default();
            if e.kind == "page" && social(h) && u.path().contains("/status/") {
                e.kind = "post".into()
            }
            if mail_host(h) && e.kind != "message" {
                e.kind = "mail".into()
            }
        }
        e.url = link;
    }
    let chat = screen && private_chat(e);
    if chat && e.kind == "clip" {
        return false;
    }
    if screen
        && !prefs.visible_text
        && (chat || matches!(e.kind.as_str(), "focus" | "page" | "post" | "mail"))
    {
        e.text.clear();
    }
    // Stored and searchable, but not handed to agents automatically.
    if chat || screen && e.kind == "mail" {
        e.shared = false;
    }
    // The words that say so stand at the end of a title, where a long one is cut. Everything that keeps a private window on
    // this Mac goes by them.
    let private = private_window(&e.title);
    e.title = scrub(&e.title, prefs, 240);
    if private && !private_window(&e.title) {
        e.title = format!("{} — Private Browsing", shorten(&e.title, 220));
    }
    e.text = scrub(original_prompt(&e.text), prefs, 8192);
    e.project = scrub(&e.project, prefs, 240);
    e.app = scrub(&e.app, prefs, 80);
    !e.title.is_empty() || !e.text.is_empty() || !e.url.is_empty()
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn private_window_labels_are_kept_like_ordinary_pages() {
        let p = Preferences::default();
        for source in ["screen", "browser"] {
            for label in [
                "Incognito",
                "InPrivate",
                "Private Browsing",
                "Privévenster",
                "Navegación privada",
                "Ventana privada",
                "Incógnito",
                "Privates Fenster",
                "Private tab",
            ] {
                let mut event = Event {
                    source: source.into(),
                    kind: "page".into(),
                    app: "Browser".into(),
                    title: format!("Ferns — {label}"),
                    text: "hidden passage".into(),
                    url: "https://example.org/fern".into(),
                    at: 1,
                    ..Default::default()
                };
                // By design: private windows are captured too.
                assert!(prepare(&mut event, &p), "{label}");
                // ... but never sent to Claude.
                assert!(private_window(&event.title), "{label}");
            }
        }
        let mut prompt = Event {
            source: "codex".into(),
            kind: "prompt".into(),
            app: "Codex".into(),
            title: "Test a private window".into(),
            text: "Check privacy".into(),
            at: 1,
            ..Default::default()
        };
        assert!(prepare(&mut prompt, &p));
    }

    #[test]
    fn recovery_links_are_not_capture_or_reference_material() {
        let p = Preferences::default();
        for route in [
            "reset-password/123",
            "nl/RESET_PASSWORD/123",
            "re%73et-password/t",
            "password/reset/t",
            "account/recovery/",
            "#/password-reset/t",
        ] {
            let url = format!("https://example.test/{route}");
            assert!(clean_url(&url, &p).is_none());
            assert_eq!(scrub(&url, &p, 1024), "[private link]");
            let mut item = Event {
                app: "Chrome".into(),
                source: "screen".into(),
                kind: "page".into(),
                at: 1,
                url,
                ..Default::default()
            };
            assert!(!prepare(&mut item, &p));
        }
        assert!(clean_url("https://example.test/reset-password-design", &p).is_some());
        assert!(clean_url("file:///notes/forgot-password.md", &p).is_some());
    }
    #[test]
    fn values_are_told_from_words_about_them() {
        let sets: serde_json::Value =
            serde_json::from_str(include_str!("../Tests/Replies/screens.json")).unwrap();
        let text = |s: &serde_json::Value| s["answer"].as_str().unwrap().to_owned();
        let wrong: Vec<String> = ["ordinary", "secret"]
            .iter()
            .flat_map(|kind| {
                sets[kind]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(move |s| (*kind == "secret", s))
            })
            .filter(|(hidden, s)| secret_value(&text(s)) != *hidden)
            .map(|(hidden, s)| {
                format!(
                    "{} {}",
                    if hidden { "missed" } else { "wrongly hidden" },
                    s["name"]
                )
            })
            .collect();
        assert!(wrong.is_empty(), "{wrong:#?}");
        // Cut anywhere, with any character beside it: an answer, never a panic (this runs inside the app).
        for screen in ["ordinary", "secret"]
            .iter()
            .flat_map(|k| sets[k].as_array().unwrap())
        {
            let whole = text(screen).replace(' ', " é🍋");
            for (i, _) in whole.char_indices().step_by(7) {
                secret_value(&whole[i..]);
                secret_value(&whole[..i]);
                secret_value(&text(screen).chars().skip(i).collect::<String>());
            }
        }
    }
    #[test]
    fn named_settings_are_secret_only_with_a_value() {
        for secret in [
            "DB_PASSWORD=tulip-gate-2",
            "export STRIPE_SECRET_KEY=whsec-tulip",
            "AWS_SECRET_ACCESS_KEY = tulip",
            "GITHUB_TOKEN: tulipgate",
            "db_password: tulip",
            "\"SENTRY_AUTH_TOKEN\": \"tulip\"",
            "SECRET_KEY_BASE=tulip",
            "OPENAI_API_KEY='tulip gate'",
        ] {
            assert!(sensitive_visual(secret), "{secret}");
        }
        for plain in [
            "passwordless sign-in: enabled",
            "Go passwordless = fewer resets",
            "Set DB_PASSWORD in your shell first",
            "DB_PASSWORD",
            "DB_PASSWORD=",
            "DB_PASSWORD=\nCACHE=on",
            "MAX_TOKENS=4096",
            "token_count: 12",
            "next_token = tokens[i]",
            "TOKENIZER=fast",
            "The secretary: a play",
            "SECRETS_DIR",
            "GITHUB_TOKEN: ${{ secrets.GITHUB_TOKEN }}",
            "DB_PASSWORD=$PASS",
            "DB_PASSWORD=<your value>",
        ] {
            assert!(!sensitive_visual(plain), "{plain}");
        }
        let kept = scrub(
            "CACHE=on DB_PASSWORD=tulip-gate-2 DB_HOST=garden",
            &Preferences::default(),
            300,
        );
        assert!(
            kept.contains("CACHE=on") && kept.contains("DB_HOST=garden") && !kept.contains("tulip"),
            "{kept}"
        );
    }
    #[test]
    fn redacts_tokens_and_rejects_sensitive_links() {
        let mut p = Preferences {
            mail: true,
            ..Default::default()
        };
        p.excluded_domains.push("work.test".into());
        // Only the owner's excluded domains and script addresses are refused.
        for v in ["https://sub.work.test./info", "javascript:hi"] {
            assert!(clean_url(v, &p).is_none(), "{v}");
        }
        for (v, kept) in [
            (
                "file:///Users/me/Desktop/notes.html",
                "file:///Users/me/Desktop/notes.html",
            ),
            ("https://foo:secret@safe.site/", "https://safe.site/"),
            ("https://any.test/oauth/code", "https://any.test/oauth/code"),
            (
                "https://mail.google.com/settings",
                "https://mail.google.com/settings",
            ),
            ("https://x.com/messages/42", "https://x.com/messages/42"),
            (
                "https://www.google.com/search?q=spring+easing",
                "https://www.google.com/search?q=spring+easing",
            ),
            (
                "https://app.test/cb?code=abc&state=xyz",
                "https://app.test/cb",
            ),
            ("https://app.test/r?access_token=abc", "https://app.test/r"),
        ] {
            assert_eq!(clean_url(v, &p).as_deref(), Some(kept), "{v}");
        }
        assert_eq!(
            clean_url("https://x.com/Flow/status/212344/photo/1?s=20", &p).unwrap(),
            "https://x.com/flow/status/212344"
        );
        assert_eq!(
            clean_url("https://mail.google.com/mail/u/0/#inbox/ABcdef01234", &p).unwrap(),
            "https://mail.google.com/mail/u/0/#inbox/ABcdef01234"
        );
        let s = scrub(
            "foo password=DontKeepThis api_key: abcde sk-12345678901 4242 4242 4242 4242 https://safe.org/path?token=hide http://u:p@foo.invalid/ https://work.test/private",
            &p,
            300,
        );
        for bad in [
            "DontKeepThis",
            "abcde",
            "12345678901",
            "4242",
            "hide",
            "u:p",
            "work.test",
        ] {
            assert!(!s.contains(bad), "{s}")
        }
    }
    // What each wall does with a text: the words that are gone from the store and for agents, and whether a reply or a prompt
    // leaves it out.
    fn walls(text: &str) -> serde_json::Value {
        let stored = scrub(text, &Preferences::default(), 8192);
        let read = safe(&stored);
        let gone = |kept: &str| -> Vec<String> {
            let words = text.split_whitespace().filter(|w| w.len() > 2);
            words
                .filter(|w| !kept.contains(*w))
                .map(str::to_owned)
                .collect()
        };
        serde_json::json!({"stored": gone(&stored), "agent": gone(&read), "reply": sensitive_visual(text), "prompt": secret_value(text)})
    }
    // Every made-up text there is, by name.
    fn made_up() -> Vec<(String, String)> {
        let of = |v: &serde_json::Value, k: &str| -> Vec<(String, String)> {
            v.as_array()
                .unwrap()
                .iter()
                .map(|s| {
                    let text = s[k].as_str().unwrap().to_owned();
                    (
                        s["name"]
                            .as_str()
                            .map_or(text.clone(), |n| format!("screen: {n}")),
                        text,
                    )
                })
                .collect()
        };
        let set: serde_json::Value =
            serde_json::from_str(include_str!("../Tests/Secrets.json")).unwrap();
        let screens: serde_json::Value =
            serde_json::from_str(include_str!("../Tests/Replies/screens.json")).unwrap();
        let mut all = Vec::new();
        for k in ["secret", "ordinary", "goods"] {
            all.extend(of(&set[k], "text"));
        }
        for k in ["secret", "ordinary"] {
            all.extend(of(&set["pages"][k], "text"));
            all.extend(of(&screens[k], "answer"));
        }
        all
    }
    // Tests/Held60.json is what build 60 did with each of these texts, written by a run of its code. The walls may
    // become stricter, never looser. Goods codes are the one exception: they are no secret.
    #[test]
    fn nothing_that_build_60_held_goes_out() {
        let was: serde_json::Value =
            serde_json::from_str(include_str!("../Tests/Held60.json")).unwrap();
        let set: serde_json::Value =
            serde_json::from_str(include_str!("../Tests/Secrets.json")).unwrap();
        let goods: Vec<&str> = set["goods"]
            .as_array()
            .unwrap()
            .iter()
            .map(|g| g["text"].as_str().unwrap())
            .collect();
        let mut looser = Vec::new();
        let mut compared = 0;
        for (name, text) in made_up() {
            if goods.contains(&text.as_str()) {
                continue;
            }
            let was = was
                .get(&name)
                .unwrap_or_else(|| panic!("not in Tests/Held60.json: {name}"));
            let now = walls(&text);
            compared += 1;
            for wall in ["stored", "agent"] {
                for word in was[wall].as_array().unwrap() {
                    if !now[wall].as_array().unwrap().contains(word) {
                        looser.push(format!("{wall}: {word} of {name}"));
                    }
                }
            }
            for wall in ["reply", "prompt"] {
                if was[wall] == true && now[wall] == false {
                    looser.push(format!("{wall}: {name}"));
                }
            }
        }
        println!("{compared} made-up texts compared with build 60");
        assert!(compared > 250 && looser.is_empty(), "{looser:#?}");
    }
    // Tests/Secrets.json: what each wall lets out, and what it takes from ordinary lines.
    #[test]
    fn secrets_beside_their_label_stay_and_ordinary_lines_go() {
        let set: serde_json::Value =
            serde_json::from_str(include_str!("../Tests/Secrets.json")).unwrap();
        let held60: serde_json::Value =
            serde_json::from_str(include_str!("../Tests/Held60.json")).unwrap();
        let p = Preferences::default();
        let mut out: std::collections::BTreeMap<(&str, &str), Vec<String>> = Default::default();
        let mut note = |kind, wall, wrong: bool, line: &str| {
            let list = out.entry((kind, wall)).or_default();
            if wrong {
                list.push(line.to_owned());
            }
        };
        for s in set["secret"].as_array().unwrap() {
            let text = s["text"].as_str().unwrap();
            let gives = |t: &str| {
                s["values"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .any(|v| t.contains(v.as_str().unwrap()))
            };
            let stored = scrub(text, &p, 8192);
            // Only what looks like a secret in itself is erased for good. The rest is held back below.
            let mixed = s["values"].as_array().unwrap().iter().any(|v| {
                let v = v.as_str().unwrap();
                v.chars().any(char::is_alphabetic) && v.chars().any(|c| c.is_ascii_digit())
            });
            note("secret", "stored", mixed && gives(&stored), text);
            note("secret", "agent", gives(&safe(&stored)), text);
            note("secret", "agent, older history", gives(&safe(text)), text);
            note("secret", "reply", !sensitive_visual(text), text);
            note("secret", "prompt", !secret_value(text), text);
            // Cut anywhere, with any character beside it: an answer, never a panic.
            let odd = text.replace(' ', " é🍋 ");
            for (i, _) in odd.char_indices() {
                told(&odd[i..]);
                told(&odd[..i]);
            }
        }
        for s in set["pages"]["secret"].as_array().unwrap() {
            let text = s["text"].as_str().unwrap();
            let read = safe(&scrub(text, &p, 8192));
            let open = |v: &serde_json::Value| read.contains(v.as_str().unwrap());
            note(
                "secret page",
                "agent",
                s["values"].as_array().unwrap().iter().any(open),
                text,
            );
        }
        for s in set["goods"].as_array().unwrap() {
            let text = s["text"].as_str().unwrap();
            let stored = scrub(text, &p, 8192);
            note("goods code", "stored", stored != text, text);
            note("goods code", "agent", safe(text) != text, text);
            note("goods code", "reply", sensitive_visual(text), text);
            note("goods code", "prompt", secret_value(text), text);
        }
        for s in set["ordinary"].as_array().unwrap() {
            let text = s["text"].as_str().unwrap();
            let (now, was) = (walls(text), &held60[text]);
            // English goes by the topic as well: a line that names a password is not shared. It loses no more than before.
            let english = s["lang"] == "en";
            for wall in ["stored", "agent", "reply", "prompt"] {
                let lost = now[wall] == true || now[wall].as_array().is_some_and(|w| !w.is_empty());
                // What build 60 kept out of a prompt to an agent stays out.
                let before = now[wall] == was[wall] && (english || wall == "prompt");
                note("ordinary", wall, lost && !before, text);
            }
        }
        for ((kind, wall), wrong) in &out {
            println!("{kind} · {wall}: {} wrong {wrong:#?}", wrong.len());
        }
        assert!(out.values().all(Vec::is_empty));
    }
    #[test]
    fn a_long_page_is_read_in_a_few_milliseconds() {
        for page in [
            "Password · Tulip88Gate · ".repeat(360),
            "Ask the desk for the wifi password. The heron nests in May · API key docs · Order 84713000 · ".repeat(96),
        ] {
            let best = (0..20)
                .map(|_| {
                    let start = std::time::Instant::now();
                    std::hint::black_box(safe(&page));
                    start.elapsed()
                })
                .min()
                .unwrap();
            println!("{} characters: {best:?} for an agent's read", page.chars().count());
            assert!(best.as_millis() < 5 || cfg!(debug_assertions), "{best:?}");
        }
    }
    #[test]
    fn a_secret_on_another_row_is_held_back_when_read() {
        for (text, kept, gone) in [
            (
                "wachtwoord:\nTulip88Gate\nThe heron nests in May",
                "The heron nests in May",
                "Tulip88Gate",
            ),
            (
                "email,password\nsam@garden.test,Velvet88Lemon!",
                "",
                "Velvet88Lemon",
            ),
            (
                "curl -u sam:tulip7gate https://api.garden.test\nThe heron nests in May",
                "The heron nests in May",
                "tulip7gate",
            ),
            (
                "sam 14:51: [not saved]\nMe 14:52: Tulip88Gate\nsam 14:53: thanks",
                "sam 14:53: thanks",
                "Tulip88Gate",
            ),
            (
                "What is the wifi password?\n\n> \n>\n> Tulip88Gate\nThe heron nests in May",
                "The heron nests in May",
                "Tulip88Gate",
            ),
            (
                "Container MSKU4829137 is released\nPIN: 482913 at terminal North",
                "PIN: 482913",
                "zz",
            ),
        ] {
            let read = safe(text);
            assert!(
                read.contains(kept) && !read.contains(gone),
                "{text} -> {read}"
            );
        }
    }
    #[test]
    fn links_keep_goods_codes_and_lose_keys() {
        let p = Preferences::default();
        for (link, kept) in [
            ("https://tariff.test/code?commodity_code=84713000", true),
            ("https://tariff.test/code?hs_code=tulipgate", false),
            ("https://app.test/reset?resetToken=abcdef", false),
            ("https://app.test/in?ticket=ST-12-abcdef", false),
            ("https://meet.test/j/99?pwd=abcdef", false),
            ("https://app.test/in?verification_code=482913", false),
            ("https://app.test/in?code=482913", false),
        ] {
            let clean = clean_url(link, &p).unwrap();
            assert_eq!(clean.contains('?'), kept, "{link} -> {clean}");
        }
        assert!(
            private_window("Google\nFern - Brave (Private)")
                && private_window("Brave Browser\nNew tab - Brave (Tor)")
        );
        assert!(!private_window(
            "Google Chrome\nRoadmap (Private) - Google Chrome"
        ));
        for (page, money) in [
            ("https://developer.paypal.com/dashboard/accounts", true),
            ("https://www.paypal.com/myaccount", true),
            ("https://laden.test/kasse", true),
            ("https://laden.test/de/bezahlen/schritt-2", true),
        ] {
            assert_eq!(money_page(page), money, "{page}");
        }
    }
    #[test]
    fn a_long_title_keeps_the_mark_of_a_private_window() {
        let mut e = Event {
            source: "screen".into(),
            kind: "page".into(),
            app: "Safari".into(),
            title: format!("{} — Private Browsing", "Ferns and herons ".repeat(20)),
            url: "https://example.org/fern".into(),
            at: 1,
            ..Default::default()
        };
        assert!(prepare(&mut e, &Preferences::default()));
        assert!(
            private_window(&e.title) && e.title.chars().count() <= 242,
            "{}",
            e.title
        );
        // The subject of a mail from the browser's own history never passes the reader of sign-in codes.
        let p = Preferences::default();
        for (subject, code) in [
            ("Your Lumen login code is 482913 - Gmail", "482913"),
            ("482913 is your Lumen login code - Gmail", "482913"),
        ] {
            assert!(!scrub(subject, &p, 240).contains(code), "{subject}");
        }
        assert!(secret_value("Je Lumen inlogcode: 4829 - Gmail"));
        for subject in [
            "Your HS code is 84713000",
            "Your discount code is 2026",
            "Your code is 1200 lines long",
        ] {
            assert_eq!(scrub(subject, &p, 240), subject);
        }
    }
}
