use crate::{
    native_command::{self, NativeCommand, SysctlKey},
    recorder::Recorder,
};
use std::sync::atomic::{AtomicBool, Ordering};
use std::time::Instant;
use tauri::State;

static RUNNING: AtomicBool = AtomicBool::new(false);
struct RunGuard;
impl Drop for RunGuard {
    fn drop(&mut self) {
        RUNNING.store(false, Ordering::Release);
    }
}
fn resolve(id: &str) -> Option<NativeCommand> {
    Some(match id {
        "default-route" => NativeCommand::DefaultRoute,
        "battery-status" => NativeCommand::BatteryStatus,
        "interface-list" => NativeCommand::InterfaceList,
        "cpu-brand" => NativeCommand::SysctlValue(SysctlKey::CpuBrand),
        "performance-cores" => NativeCommand::SysctlValue(SysctlKey::PerformanceCores),
        "efficiency-cores" => NativeCommand::SysctlValue(SysctlKey::EfficiencyCores),
        "swap-usage" => NativeCommand::SwapUsage,
        "vm-stat" => NativeCommand::VmStat,
        "memory-pressure" => NativeCommand::MemoryPressure,
        "smart-battery" => NativeCommand::SmartBattery,
        _ => return None,
    })
}
#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct CommandResult {
    success: bool,
    output: String,
    elapsed_ms: u128,
    recording_error: Option<String>,
}
fn excerpt(s: &str) -> String {
    const LIMIT: usize = 4096;
    if s.len() <= LIMIT {
        return s.to_owned();
    }
    let mut end = LIMIT;
    while !s.is_char_boundary(end) {
        end -= 1;
    }
    format!(
        "{}\n[Output truncated in Flight Recorder; {} bytes total]",
        &s[..end],
        s.len()
    )
}
fn record_result(
    recorder: &Recorder,
    id: &str,
    success: bool,
    elapsed_ms: u128,
    output: &str,
) -> Result<(), String> {
    let message = format!(
        "Command {id}: {} in {elapsed_ms} ms\n{}",
        if success { "succeeded" } else { "failed" },
        excerpt(output)
    );
    recorder.record(
        "automation",
        if success { "info" } else { "error" },
        &message,
    )
}
#[tauri::command]
pub async fn run_approved_command(
    id: String,
    recorder: State<'_, Recorder>,
) -> Result<CommandResult, String> {
    let command = resolve(&id).ok_or("Command is not approved")?;
    if RUNNING
        .compare_exchange(false, true, Ordering::Acquire, Ordering::Relaxed)
        .is_err()
    {
        return Err("Another command is running".into());
    }
    let _guard = RunGuard;
    let start = Instant::now();
    let result = tauri::async_runtime::spawn_blocking(move || native_command::run(command)).await;
    let (success, output) = match result {
        Ok(Ok(value)) => (true, value),
        Ok(Err(error)) => (false, error.to_string()),
        Err(error) => (false, format!("Command worker failed: {error}")),
    };
    let elapsed_ms = start.elapsed().as_millis();
    let recording_error = record_result(&recorder, &id, success, elapsed_ms, &output).err();
    Ok(CommandResult {
        success,
        output,
        elapsed_ms,
        recording_error,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn rejects_unapproved_input() {
        for id in [
            "",
            "sh",
            "/bin/sh",
            "battery-status;id",
            "battery-status\n",
            "$(id)",
            "DEFAULT-ROUTE",
            "default-route --help",
            "smart-battery\0",
        ] {
            assert!(resolve(id).is_none(), "{id:?}");
        }
        for id in [
            "default-route",
            "battery-status",
            "interface-list",
            "cpu-brand",
            "performance-cores",
            "efficiency-cores",
            "swap-usage",
            "vm-stat",
            "memory-pressure",
            "smart-battery",
        ] {
            assert!(resolve(id).is_some(), "{id}");
        }
    }
    #[test]
    fn excerpt_limits_bytes_and_preserves_utf8() {
        assert_eq!(excerpt("ok"), "ok");
        let value = "é".repeat(4097);
        let result = excerpt(&value);
        assert!(result.starts_with(&"é".repeat(2048)));
        assert!(result.contains("truncated"));
    }
    #[test]
    fn records_actual_success_and_failure_in_sqlite() {
        let dir =
            std::env::temp_dir().join(format!("aegis-command-results-{}", std::process::id()));
        std::fs::create_dir_all(&dir).unwrap();
        let db = dir.join("events.sqlite3");
        let recorder = Recorder::open(db.clone()).unwrap();
        let actual = native_command::run(resolve("cpu-brand").unwrap()).unwrap();
        record_result(&recorder, "cpu-brand", true, 42, &actual).unwrap();
        record_result(&recorder, "cpu-brand", false, 3, "test failure").unwrap();
        let output = std::process::Command::new("/usr/bin/sqlite3")
            .arg(&db)
            .arg("SELECT severity || ':' || message FROM events ORDER BY id")
            .output()
            .unwrap();
        let text = String::from_utf8(output.stdout).unwrap();
        assert!(text.contains("info:Command cpu-brand: succeeded in 42 ms"));
        assert!(text.contains(actual.trim()));
        assert!(text.contains("error:Command cpu-brand: failed in 3 ms\ntest failure"));
        drop(recorder);
        std::fs::remove_dir_all(dir).unwrap();
    }
}
