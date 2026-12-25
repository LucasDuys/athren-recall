//! Two local comparison models. The caller passes bounded feature bits after a
//! deliberate choice, never the prompt, window name, URL or event identifier.
//! These predictions are evaluated before learning and never drive an edit.
use crate::{Preferences, Result, store};
use rusqlite::Connection;
use serde::{Deserialize, Serialize};
use serde_json::{Value, json};

const KEY: &str = "choice-model-v1";
const WIDTH: usize = 12;
const MAX: usize = 6;
const ABSTAIN: i8 = -1;

#[derive(Default, Deserialize, Serialize)]
struct Results {
    correct: u64,
    extra: u64,
    wrong: u64,
    missed: u64,
}
impl Results {
    fn compare(&mut self, guess: i8, choice: i8) {
        if guess == choice {
            self.correct += 1;
        } else if guess == ABSTAIN {
            self.missed += 1;
        } else if choice == ABSTAIN {
            self.extra += 1;
        } else {
            self.wrong += 1;
        }
    }
}

#[derive(Deserialize, Serialize)]
struct Model {
    weights: [f32; WIDTH],
    n: u64,
    baseline: Results,
    shadow: Results,
}

impl Default for Model {
    fn default() -> Self {
        // Start on the existing policy. Every item has a bias flag and
        // only the original recommendation has the second flag.
        let mut weights = [0.0; WIDTH];
        weights[0] = -0.5;
        weights[1] = 1.0;
        Self {
            weights,
            n: 0,
            baseline: Results::default(),
            shadow: Results::default(),
        }
    }
}

impl Model {
    fn observe(&mut self, features: &[u16], choice: i8, train: bool) -> Result<()> {
        if features.is_empty()
            || features.len() > MAX
            || choice < ABSTAIN
            || choice >= features.len() as i8
            || features
                .iter()
                .any(|bits| bits & 1 == 0 || bits >> WIDTH != 0)
            || features.iter().filter(|&&bits| bits & 2 != 0).count() > 1
        {
            return Err("Supply one to six candidate masks and a choice or abstention.".into());
        }
        let mut masses = [0.0; MAX];
        let (mut guess, mut baseline, mut best, mut total) = (ABSTAIN, ABSTAIN, 0.0_f32, 1.0_f32);
        for (i, &bits) in features.iter().enumerate() {
            if bits & 2 != 0 {
                baseline = i as i8;
            }
            let mut score = 0.0;
            for (j, weight) in self.weights.iter().enumerate() {
                if bits & (1 << j) != 0 {
                    score += weight;
                }
            }
            if score > best {
                best = score;
                guess = i as i8;
            } else if score == best {
                guess = ABSTAIN;
            }
            // Abstaining is an explicit alternative with fixed logit zero.
            masses[i] = score.exp();
            total += masses[i];
        }
        self.baseline.compare(baseline, choice);
        self.shadow.compare(guess, choice);
        self.n += 1;
        if train {
            let rate = 0.16 / (1.0 + self.n as f32 * 0.002).sqrt();
            for (j, weight) in self.weights.iter_mut().enumerate() {
                let mut gradient = -0.005 * *weight;
                for (i, &bits) in features.iter().enumerate() {
                    if bits & (1 << j) != 0 {
                        gradient += f32::from(i as i8 == choice) - masses[i] / total;
                    }
                }
                *weight = (*weight + rate * gradient).clamp(-3.0, 3.0);
            }
        }
        Ok(())
    }
}

#[derive(Default, Deserialize, Serialize)]
struct Local {
    started: i64,
    reference: Model,
    destination: Model,
}

pub fn reset(db: &Connection) -> Result<()> {
    db.execute("DELETE FROM options WHERE k=?", [KEY])?;
    Ok(())
}

pub fn expire(db: &Connection, cutoff: i64) -> Result<()> {
    db.execute(
        "DELETE FROM options WHERE k=?1 AND json_extract(v,'$.started') < ?2",
        rusqlite::params![KEY, cutoff],
    )?;
    Ok(())
}

pub fn perform(
    db: &mut Connection,
    prefs: &Preferences,
    request: &Value,
    now: i64,
) -> Result<Value> {
    let tx = db.transaction()?;
    if request["op"] == "resetRanking" {
        reset(&tx)?;
        tx.commit()?;
        return Ok(json!(true));
    }
    expire(&tx, now - prefs.days.clamp(1, 30) * store::DAY)?;
    let mut local = match store::value(&tx, KEY)? {
        Some(text) => serde_json::from_str::<Local>(&text)?,
        None => Local {
            started: now,
            ..Default::default()
        },
    };
    if request["op"] == "rankingFeedback" {
        if !prefs.learning || !prefs.assist || !prefs.agents || !prefs.activity || prefs.paused {
            return Ok(json!(false));
        }
        let model = match request["family"].as_str() {
            Some("reference") => &mut local.reference,
            Some("destination") if prefs.destinations => &mut local.destination,
            _ => return Err("Choose an enabled ranking family.".into()),
        };
        let xs = request["masks"]
            .as_array()
            .filter(|a| a.len() <= MAX)
            .ok_or("Too many choices.")?;
        let bits = xs
            .iter()
            .map(|x| serde_json::from_value::<u16>(x.clone()))
            .collect::<serde_json::Result<Vec<_>>>()?;
        model.observe(
            &bits,
            serde_json::from_value(request["choice"].clone())?,
            true,
        )?;
        store::set(&tx, KEY, &serde_json::to_string(&local)?)?;
        tx.commit()?;
        return Ok(json!(true));
    }
    tx.commit()?;
    Ok(json!({"references":local.reference.n,"destinations":local.destination.n}))
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::time::Instant;

    // Deterministic work traces with different preferences per profile. No
    // user text or history. Derive a baseline decision before assigning
    // preference labels. Ties and insufficient evidence mean abstention.
    fn best(scores: &[i32], threshold: i32) -> i8 {
        let hi = scores.iter().max().copied().unwrap_or_default();
        if hi < threshold || scores.iter().filter(|&&s| s == hi).count() != 1 {
            ABSTAIN
        } else {
            scores.iter().position(|&s| s == hi).unwrap() as i8
        }
    }

    fn trace(state: &mut u64, route: bool, profile: usize) -> (Vec<u16>, i8) {
        let mut next = || {
            *state = state.wrapping_mul(6364136223846793005).wrapping_add(1);
            (*state >> 32) as u16
        };
        let mut xs = Vec::new();
        let mut policy = Vec::new();
        let mut preference = Vec::new();
        let age_limit = next() % 3;
        let direct = next() % 2;
        for _ in 0..1 + next() % 5 {
            let age = next() % (4 + age_limit);
            let terms = next() % 4;
            let source = next() % 4;
            let same = next() % 2;
            let (flags, base, extra) = if route {
                let app = next() % 3;
                let flags = [
                    age == 0,
                    age < 3,
                    same == 1,
                    terms > 0,
                    terms >= 2,
                    terms >= 3,
                    direct == 1,
                    app == 0,
                    app == 1,
                    next().is_multiple_of(2),
                ];
                let base =
                    i32::from(2 * terms + same) + 2 * i32::from(direct) + i32::from(age == 0);
                (flags, base, [0, 1, 2, 5, 6, 7, 8, 9][profile])
            } else {
                let pin = next().is_multiple_of(4);
                let reuse = next().is_multiple_of(3);
                let timed = next().is_multiple_of(5);
                let flags = [
                    pin,
                    reuse,
                    age == 0,
                    age < 3,
                    same == 1,
                    source == 0,
                    source == 1,
                    source == 2,
                    terms > 0,
                    timed,
                ];
                let base = i32::from(same)
                    + 3 * i32::from(terms > 0)
                    + 2 * i32::from(age == 0)
                    + 2 * i32::from(timed)
                    + i32::from(pin);
                (flags, base, [0, 1, 2, 4, 5, 6, 7, 9][profile])
            };
            xs.push(
                flags
                    .iter()
                    .enumerate()
                    .fold(1_u16, |m, (i, flag)| m | (u16::from(*flag) << (i + 2))),
            );
            policy.push(base);
            preference.push(
                base + 3 * i32::from(flags[extra]) - 1 + i32::from(next().is_multiple_of(13)),
            );
        }
        let threshold = if route { 7 } else { 5 };
        if let Ok(i) = usize::try_from(best(&policy, threshold)) {
            xs[i] |= 2;
        }
        (xs, best(&preference, threshold))
    }

    #[test]
    fn bounded_choice_comparison_and_heldout_evaluation() -> Result<()> {
        let mut local = Local::default();
        for (family, model) in [
            ("reference", &mut local.reference),
            ("destination", &mut local.destination),
        ] {
            let mut times = Vec::new();
            for profile in 0..8 {
                let mut state = 0xafe5_1ce1_u64 + profile as u64;
                let mut trained = Model::default();
                let mut seen = std::collections::HashSet::new();
                for _ in 0..256 {
                    let (xs, expected) = trace(&mut state, family == "destination", profile);
                    seen.insert(xs.clone());
                    trained.observe(&xs, expected, true)?;
                }
                model.weights = trained.weights;
                let frozen = model.weights;
                for _ in 0..128 {
                    let (xs, expected) = loop {
                        let pair = trace(&mut state, family == "destination", profile);
                        if seen.insert(pair.0.clone()) {
                            break pair;
                        }
                    };
                    let before = Instant::now();
                    model.observe(&xs, expected, false)?;
                    times.push(before.elapsed().as_nanos());
                }
                assert_eq!(frozen, model.weights);
            }
            times.sort_unstable();
            for (method, r) in [("policy", &model.baseline), ("shadow", &model.shadow)] {
                assert_eq!(r.correct + r.extra + r.wrong + r.missed, 1024);
                assert!(r.correct > 0 && r.correct < 1024);
                println!(
                    "held-out {family} · {method} · synthetic 1024 · correct {} extra {} wrong {} missed {} p95 {} ns",
                    r.correct,
                    r.extra,
                    r.wrong,
                    r.missed,
                    times[times.len() * 95 / 100]
                );
            }
        }
        let bytes = serde_json::to_vec(&local)?.len();
        println!(
            "choice models · {} bytes in memory, {bytes} bytes serialized",
            std::mem::size_of::<Local>()
        );
        assert!(bytes < 4096);
        Ok(())
    }
}
