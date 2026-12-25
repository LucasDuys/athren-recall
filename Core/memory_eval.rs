// Builds the disposable store for Tests/MemoryEval.py. Ignored by default.
// Real ingestion re-dates fresh items to now, so this seeder writes the same
// rows with their synthetic ages through the ordinary privacy filter.
use super::*;
use rusqlite::params;
use std::fs;

#[test]
#[ignore]
fn seed() -> Result<()> {
    let Ok(spec) = std::env::var("RECALL_MEMORY_EVAL") else {
        return Ok(());
    };
    let spec: Value = serde_json::from_str(&fs::read_to_string(spec)?)?;
    let path = Path::new(text(&spec, "db"));
    assert!(path.to_string_lossy().contains("/recall-clients-"));
    let mut db = store::open(path, text(&spec, "key"), false)?;
    let now = Utc::now().timestamp_millis();
    store::configure(
        &mut db,
        serde_json::from_value(spec["preferences"].clone())?,
        now,
    )?;
    let p = store::prefs(&db)?;
    let mut ids = Vec::new();
    for (i, item) in spec["items"].as_array().ok_or("items")?.iter().enumerate() {
        let mut e: Event = serde_json::from_value(item.clone())?;
        e.at = now - (item["hours"].as_f64().ok_or("hours")? * 3_600_000.0) as i64;
        let id =
            store::record(&db, &p, e, &format!("eval:{i}"))?.ok_or(format!("excluded item {i}"))?;
        db.execute(
            "UPDATE events SET pinned=?,shared=? WHERE id=?",
            params![item["pinned"] == true, item["shared"] == true, id],
        )?;
        ids.push(id);
    }
    fs::write(text(&spec, "ids"), serde_json::to_string(&ids)?)?;
    Ok(())
}
