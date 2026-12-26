use serde::Serialize;
use std::{
    path::PathBuf,
    process::Command,
    sync::Mutex,
    time::{Instant, SystemTime, UNIX_EPOCH},
};
use tauri::{Manager, State};

pub struct Recorder {
    path: PathBuf,
    lock: Mutex<()>,
    last_sample: Mutex<Option<Instant>>,
    last_interface: Mutex<Option<Option<String>>>,
}
#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct Event {
    id: i64,
    timestamp: i64,
    kind: String,
    severity: String,
    message: String,
}
fn quote(s: &str) -> String {
    format!("'{}'", s.replace('\'', "''"))
}
fn run(path: &std::path::Path, sql: &str) -> Result<String, String> {
    let output = Command::new("/usr/bin/sqlite3")
        .args(["-batch", "-json"])
        .arg(path)
        .arg(sql)
        .output()
        .map_err(|e| e.to_string())?;
    if !output.status.success() {
        return Err(format!(
            "SQLite: {}",
            String::from_utf8_lossy(&output.stderr).trim()
        ));
    }
    Ok(String::from_utf8_lossy(&output.stdout).into_owned())
}
fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}
impl Recorder {
    pub fn open(path: PathBuf) -> Result<Self, String> {
        let r = Self {
            path,
            lock: Mutex::new(()),
            last_sample: Mutex::new(None),
            last_interface: Mutex::new(None),
        };
        run(
            &r.path,
            "PRAGMA busy_timeout=3000; BEGIN IMMEDIATE; CREATE TABLE IF NOT EXISTS events(id INTEGER PRIMARY KEY, timestamp INTEGER NOT NULL, kind TEXT NOT NULL, severity TEXT NOT NULL, message TEXT NOT NULL); CREATE INDEX IF NOT EXISTS events_time ON events(timestamp DESC, id DESC); CREATE TABLE IF NOT EXISTS settings(id INTEGER PRIMARY KEY CHECK(id=1), retention_days INTEGER NOT NULL, max_events INTEGER NOT NULL); INSERT OR IGNORE INTO settings VALUES(1,30,10000); PRAGMA user_version=1; COMMIT;",
        )?;
        Ok(r)
    }
    pub fn record(&self, kind: &str, severity: &str, message: &str) -> Result<(), String> {
        let _guard = self.lock.lock().map_err(|e| e.to_string())?;
        let sql = format!(
            "PRAGMA busy_timeout=3000; BEGIN IMMEDIATE; INSERT INTO events(timestamp,kind,severity,message) VALUES({},{},{},{}); DELETE FROM events WHERE timestamp < strftime('%s','now') - (SELECT retention_days*86400 FROM settings WHERE id=1); DELETE FROM events WHERE id IN (SELECT id FROM events ORDER BY timestamp DESC,id DESC LIMIT -1 OFFSET (SELECT max_events FROM settings WHERE id=1)); COMMIT;",
            now(),
            quote(kind),
            quote(severity),
            quote(message)
        );
        run(&self.path, &sql)?;
        Ok(())
    }
    pub fn interface(&self, interface: Option<&str>) -> Result<(), String> {
        let mut last = self.last_interface.lock().map_err(|e| e.to_string())?;
        let next = interface.map(str::to_owned);
        if let Some(previous) = last.as_ref() {
            if *previous != next {
                self.record(
                    "system",
                    if next.is_some() { "info" } else { "warning" },
                    &format!(
                        "Default network interface changed: {} → {}",
                        previous.as_deref().unwrap_or("unavailable"),
                        next.as_deref().unwrap_or("unavailable")
                    ),
                )?;
            }
        }
        *last = Some(next);
        Ok(())
    }
    pub fn telemetry(&self, message: &str) -> Result<(), String> {
        let mut last = self.last_sample.lock().map_err(|e| e.to_string())?;
        if last.is_some_and(|v| v.elapsed().as_secs() < 60) {
            return Ok(());
        }
        self.record("telemetry", "info", message)?;
        *last = Some(Instant::now());
        Ok(())
    }
}
#[derive(Serialize, serde::Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct Settings {
    retention_days: u32,
    max_events: u32,
}
fn settings(r: &Recorder) -> Result<Settings, String> {
    let s = run(
        &r.path,
        "SELECT retention_days AS retentionDays,max_events AS maxEvents FROM settings WHERE id=1;",
    )?;
    serde_json::from_str::<Vec<Settings>>(&s)
        .map_err(|e| e.to_string())?
        .into_iter()
        .next()
        .ok_or("Missing retention settings".into())
}
#[tauri::command]
pub fn recorder_settings(r: State<'_, Recorder>) -> Result<Settings, String> {
    settings(&r)
}
#[tauri::command]
pub fn set_recorder_settings(
    r: State<'_, Recorder>,
    retention_days: u32,
    max_events: u32,
) -> Result<(), String> {
    if !(1..=3650).contains(&retention_days) || !(100..=100000).contains(&max_events) {
        return Err("Retention must be 1–3650 days and 100–100000 events".into());
    }
    let _guard = r.lock.lock().map_err(|e| e.to_string())?;
    run(
        &r.path,
        &format!(
            "PRAGMA busy_timeout=3000; BEGIN IMMEDIATE; UPDATE settings SET retention_days={retention_days}, max_events={max_events} WHERE id=1; DELETE FROM events WHERE timestamp < strftime('%s','now') - {retention_days}*86400; DELETE FROM events WHERE id IN (SELECT id FROM events ORDER BY timestamp DESC,id DESC LIMIT -1 OFFSET {max_events}); COMMIT;"
        ),
    )?;
    Ok(())
}
#[tauri::command]
pub fn recorder_events(
    r: State<'_, Recorder>,
    query: String,
    kind: String,
    severity: String,
) -> Result<Vec<Event>, String> {
    if query.len() > 256
        || !["", "application", "system", "telemetry", "automation"].contains(&kind.as_str())
        || !["", "info", "warning", "error"].contains(&severity.as_str())
    {
        return Err("Invalid event filter".into());
    }
    let sql = format!(
        "SELECT id,timestamp,kind,severity,message FROM events WHERE instr(lower(message),lower({}))>0 AND ({}='' OR kind={}) AND ({}='' OR severity={}) ORDER BY timestamp DESC,id DESC LIMIT 200;",
        quote(&query),
        quote(&kind),
        quote(&kind),
        quote(&severity),
        quote(&severity)
    );
    let result = run(&r.path, &sql)?;
    if result.trim().is_empty() {
        return Ok(vec![]);
    }
    serde_json::from_str(&result).map_err(|e| e.to_string())
}
impl<'de> serde::Deserialize<'de> for Event {
    fn deserialize<D: serde::Deserializer<'de>>(d: D) -> Result<Self, D::Error> {
        #[derive(serde::Deserialize)]
        struct Raw {
            id: i64,
            timestamp: i64,
            kind: String,
            severity: String,
            message: String,
        }
        let v = Raw::deserialize(d)?;
        Ok(Self {
            id: v.id,
            timestamp: v.timestamp,
            kind: v.kind,
            severity: v.severity,
            message: v.message,
        })
    }
}
#[tauri::command]
pub fn record_navigation(r: State<'_, Recorder>, page: String) -> Result<(), String> {
    if ![
        "overview",
        "system",
        "network",
        "automation",
        "ai",
        "files",
        "recorder",
    ]
    .contains(&page.as_str())
    {
        return Err("Unknown module".into());
    }
    r.record("application", "info", &format!("Opened {page} module"))
}
pub fn setup(app: &mut tauri::App) -> Result<(), Box<dyn std::error::Error>> {
    let dir = app.path().app_local_data_dir()?;
    std::fs::create_dir_all(&dir)?;
    let recorder =
        Recorder::open(dir.join("flight-recorder.sqlite3")).map_err(std::io::Error::other)?;
    recorder
        .record("application", "info", "AEGIS started")
        .map_err(std::io::Error::other)?;
    app.manage(recorder);
    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn events_persist_quote_safely_and_obey_count_retention() {
        let dir = std::env::temp_dir().join(format!(
            "aegis-recorder-test-{}-{}",
            std::process::id(),
            now()
        ));
        std::fs::create_dir_all(&dir).unwrap();
        let path = dir.join("test.sqlite3");
        let recorder = Recorder::open(path.clone()).unwrap();
        run(&path, "UPDATE settings SET max_events=2 WHERE id=1;").unwrap();
        run(&path, "INSERT INTO events(timestamp,kind,severity,message) VALUES(1,'system','info','expired');").unwrap();
        recorder.record("application", "info", "first").unwrap();
        assert!(
            !run(&path, "SELECT * FROM events WHERE message='expired';")
                .unwrap()
                .contains("expired")
        );
        recorder
            .record("application", "info", "quote '); DROP TABLE events; --")
            .unwrap();
        recorder
            .record("system", "warning", "interface unavailable")
            .unwrap();
        let rows: Vec<Event> =
            serde_json::from_str(&run(&path, "SELECT * FROM events ORDER BY id;").unwrap())
                .unwrap();
        assert_eq!(rows.len(), 2);
        assert_eq!(rows[0].message, "quote '); DROP TABLE events; --");
        drop(recorder);
        let reopened = Recorder::open(path.clone()).unwrap();
        assert_eq!(settings(&reopened).unwrap().max_events, 2);
        assert_eq!(
            run(&path, "SELECT count(*) AS n FROM events;")
                .unwrap()
                .trim(),
            "[{\"n\":2}]"
        );
        drop(reopened);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
