use serde::{Deserialize, Serialize};
use std::io::Write;
use std::sync::Mutex;
use tauri::Manager;
static CONTROL_LOCK: Mutex<()> = Mutex::new(());
use std::net::{SocketAddr, TcpStream};
use std::path::Path;
use std::process::Command;
use std::time::Duration;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ControlResult {
    service: String,
    action: String,
    message: String,
}

fn port_open(port: u16) -> bool {
    let timeout = Duration::from_millis(250);
    [
        SocketAddr::from(([127, 0, 0, 1], port)),
        SocketAddr::from(([0, 0, 0, 0, 0, 0, 0, 1], port)),
    ]
    .iter()
    .any(|address| TcpStream::connect_timeout(address, timeout).is_ok())
}

fn port_owner(port: u16) -> Result<Option<(i32, String)>, String> {
    let output = Command::new("/usr/sbin/lsof")
        .args(["-nP", "-t", &format!("-iTCP:{port}"), "-sTCP:LISTEN"])
        .output()
        .map_err(|e| e.to_string())?;

    if !output.status.success() {
        return Ok(None);
    }

    let text = String::from_utf8_lossy(&output.stdout);
    let mut pids: Vec<i32> = text
        .lines()
        .filter_map(|line| line.trim().parse::<i32>().ok())
        .collect();

    pids.sort_unstable();
    pids.dedup();
    if pids.len() != 1 {
        return Err("Cannot uniquely identify service process".into());
    }

    let pid = pids[0];

    let result = Command::new("/bin/ps")
        .args(["-p", &pid.to_string(), "-o", "command="])
        .output()
        .map_err(|e| e.to_string())?;

    if !result.status.success() {
        return Err("Unable to inspect service process".into());
    }

    Ok(Some((
        pid,
        String::from_utf8_lossy(&result.stdout).trim().to_string(),
    )))
}

pub(crate) fn verify_gods_eye_owner() -> Result<Option<i32>, String> {
    let owner = port_owner(4173)?;

    match owner {
        None => Ok(None),
        Some((pid, command)) => {
            let expected = format!(
                "{}/gods-eye-view/node_modules/vite/bin/vite.js",
                std::env::var("HOME").map_err(|e| e.to_string())?
            );

            let cwd = Command::new("/usr/sbin/lsof")
                .args(["-a", "-p", &pid.to_string(), "-d", "cwd", "-Fn"])
                .output()
                .map_err(|e| e.to_string())?;
            let project = Path::new(&expected)
                .ancestors()
                .nth(4)
                .ok_or("Invalid project path")?;
            let relative_owner = command.contains(" ./node_modules/vite/bin/vite.js ")
                && String::from_utf8_lossy(&cwd.stdout)
                    .lines()
                    .any(|line| line == format!("n{}", project.display()));
            if (command.contains(&expected) || relative_owner)
                && command.contains("--port 4173")
                && command.contains("--host 127.0.0.1")
            {
                Ok(Some(pid))
            } else {
                Err("Port 4173 belongs to an unexpected process".into())
            }
        }
    }
}

fn launch_gods_eye() -> Result<String, String> {
    if verify_gods_eye_owner()?.is_some() {
        return Ok("God's Eye View is already running".into());
    }

    if port_open(4173) {
        return Err("Port 4173 is occupied by an unknown process".into());
    }

    let home = std::env::var("HOME").map_err(|e| e.to_string())?;
    let project = Path::new(&home).join("gods-eye-view");

    if !project.join("node_modules/vite/bin/vite.js").is_file() {
        return Err("God's Eye View development files not found".into());
    }

    let log_dir = Path::new(&home).join("Library/Logs");
    std::fs::create_dir_all(&log_dir).map_err(|e| e.to_string())?;
    let log = std::fs::OpenOptions::new()
        .create(true)
        .append(true)
        .open(log_dir.join("aegis-gods-eye.log"))
        .map_err(|e| e.to_string())?;
    let node = ["/usr/local/bin/node", "/opt/homebrew/bin/node"]
        .into_iter()
        .find(|path| Path::new(path).is_file())
        .ok_or("Node executable not found")?;
    let mut child = Command::new(node)
        .arg(project.join("node_modules/vite/bin/vite.js"))
        .args(["--host", "127.0.0.1", "--port", "4173", "--strictPort"])
        .current_dir(project)
        .stdin(std::process::Stdio::null())
        .stderr(log.try_clone().map_err(|e| e.to_string())?)
        .stdout(log)
        .spawn()
        .map_err(|e| e.to_string())?;
    let pid = child.id() as i32;
    std::thread::spawn(move || {
        let _ = child.wait();
    });
    wait_until(|| Ok(verify_gods_eye_owner()? == Some(pid)), 100)?;

    Ok("God's Eye View listener verified".into())
}

fn stop_gods_eye() -> Result<String, String> {
    let pid = match verify_gods_eye_owner()? {
        Some(pid) => pid,
        None => return Ok("God's Eye View is already stopped".into()),
    };

    let status = Command::new("/bin/kill")
        .args(["-TERM", &pid.to_string()])
        .status()
        .map_err(|e| format!("Unable to stop service: {e}"))?;

    if !status.success() {
        return Err("Graceful termination request failed".into());
    }

    wait_until(|| Ok(!port_open(4173)), 100)?;
    Ok("God's Eye View stopped; port released".into())
}

fn open_gods_eye() -> Result<String, String> {
    if verify_gods_eye_owner()?.is_none() {
        return Err("God's Eye View is not running".into());
    }

    let status = Command::new("/usr/bin/open")
        .arg("http://127.0.0.1:4173")
        .status()
        .map_err(|e| e.to_string())?;

    if !status.success() {
        return Err("Unable to open God's Eye View".into());
    }

    Ok("God's Eye View opened in browser".into())
}

fn launch_ollama() -> Result<String, String> {
    let drive = Path::new("/Volumes/AEGIS-CORE");

    crate::storage_identity::verify_drive("core")?;

    if !drive.join("AI-Models/Ollama").is_dir() {
        return Err("External Ollama model directory missing".into());
    }

    verify_ollama_owner()?;
    if port_open(11434) {
        return Ok("Port 11434 is already listening; no launch attempted".into());
    }

    let status = Command::new("/usr/bin/open")
        .args(["-a", "/Applications/Ollama.app"])
        .status()
        .map_err(|e| e.to_string())?;

    if !status.success() {
        return Err("Unable to open Ollama".into());
    }

    wait_until(|| Ok(verify_ollama_owner()?.is_some()), 150)?;
    Ok("Ollama listener verified".into())
}

fn control(service: String, action: String) -> Result<ControlResult, String> {
    let message = match (service.as_str(), action.as_str()) {
        ("gods-eye", "start") => launch_gods_eye()?,
        ("gods-eye", "stop") => stop_gods_eye()?,
        ("gods-eye", "restart") => {
            stop_gods_eye()?;

            launch_gods_eye()?
        }
        ("gods-eye", "open") => open_gods_eye()?,

        ("ollama", "start") => launch_ollama()?,
        ("ollama", "open") => launch_ollama()?,

        _ => return Err("Service action is not approved".into()),
    };

    Ok(ControlResult {
        service,
        action,
        message,
    })
}

fn wait_until(
    mut check: impl FnMut() -> Result<bool, String>,
    attempts: usize,
) -> Result<(), String> {
    for _ in 0..attempts {
        if check()? {
            return Ok(());
        }
        std::thread::sleep(Duration::from_millis(100));
    }
    Err("Service transition timed out; inspect diagnostics and service output log".into())
}

pub(crate) fn verify_ollama_owner() -> Result<Option<i32>, String> {
    match port_owner(11434)? {
        None => Ok(None),
        Some((pid, command))
            if command.starts_with("/Applications/Ollama.app/Contents/Resources/ollama ")
                || command.starts_with("/usr/local/bin/ollama ")
                || command.starts_with("/opt/homebrew/bin/ollama ") =>
        {
            Ok(Some(pid))
        }
        _ => Err("Port 11434 belongs to an unexpected process".into()),
    }
}

#[derive(Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ActivityEntry {
    timestamp: u64,
    service: String,
    action: String,
    success: bool,
    message: String,
}

fn activity_path(app: &tauri::AppHandle) -> Result<std::path::PathBuf, String> {
    let dir = app.path().app_local_data_dir().map_err(|e| e.to_string())?;
    if dir.starts_with("/Volumes") {
        return Err("Activity log must remain on internal storage".into());
    }
    std::fs::create_dir_all(&dir).map_err(|e| e.to_string())?;
    let canonical = dir.canonicalize().map_err(|e| e.to_string())?;
    if canonical.starts_with("/Volumes") {
        return Err("Activity log resolves to external storage".into());
    }
    let path = canonical.join("service-activity.jsonl");
    if std::fs::symlink_metadata(&path).is_ok_and(|metadata| metadata.file_type().is_symlink()) {
        return Err("Activity log cannot be a symbolic link".into());
    }
    Ok(path)
}

#[tauri::command]
pub async fn get_service_activity(app: tauri::AppHandle) -> Result<Vec<ActivityEntry>, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let path = activity_path(&app)?;
        let text = match std::fs::read_to_string(path) {
            Ok(text) => text,
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => String::new(),
            Err(e) => return Err(e.to_string()),
        };
        Ok(text
            .lines()
            .rev()
            .take(200)
            .filter_map(|line| serde_json::from_str(line).ok())
            .collect())
    })
    .await
    .map_err(|e| e.to_string())?
}

#[tauri::command]
pub async fn control_service(
    app: tauri::AppHandle,
    service: String,
    action: String,
    confirmed: bool,
) -> Result<ControlResult, String> {
    tauri::async_runtime::spawn_blocking(move || {
        let _guard = CONTROL_LOCK.lock().map_err(|e| e.to_string())?;
        if matches!(action.as_str(), "stop" | "restart") && !confirmed {
            return Err("Explicit approval is required before terminating a process".into());
        }
        let path = activity_path(&app)?;
        let mut log = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(path)
            .map_err(|e| e.to_string())?;
        let result = control(service.clone(), action.clone());
        let entry = ActivityEntry {
            timestamp: std::time::SystemTime::now()
                .duration_since(std::time::UNIX_EPOCH)
                .unwrap_or_default()
                .as_secs(),
            service,
            action,
            success: result.is_ok(),
            message: match &result {
                Ok(r) => r.message.clone(),
                Err(e) => e.clone(),
            },
        };
        writeln!(
            log,
            "{}",
            serde_json::to_string(&entry).map_err(|e| e.to_string())?
        )
        .and_then(|_| log.sync_data())
        .map_err(|e| format!("Action finished but activity logging failed: {e}"))?;
        result
    })
    .await
    .map_err(|e| e.to_string())?
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn wait_handles_ready_timeout_and_error() {
        assert!(wait_until(|| Ok(true), 1).is_ok());
        assert!(wait_until(|| Ok(false), 0).is_err());
        assert_eq!(
            wait_until(|| Err("conflict".into()), 1).unwrap_err(),
            "conflict"
        );
    }
    #[test]
    fn rejects_unsupported_actions_without_process_changes() {
        assert!(control("ollama".into(), "stop".into()).is_err());
        assert!(control("unknown".into(), "start".into()).is_err());
    }
    // Explicit opt-in only: this test starts and terminates its own local service.
    #[test]
    #[ignore = "Requires user approval to start and terminate God's Eye View"]
    fn approved_gods_eye_lifecycle() {
        assert!(!port_open(4173), "Port 4173 must be free before the test");
        launch_gods_eye().expect("initial launch");
        let first = verify_gods_eye_owner().unwrap().expect("initial PID");
        let result = (|| -> Result<(), String> {
            launch_gods_eye()?; // Start must be idempotent.
            assert_eq!(verify_gods_eye_owner()?, Some(first));
            control("gods-eye".into(), "restart".into())?;
            let second = verify_gods_eye_owner()?.ok_or("Missing restarted PID")?;
            assert_ne!(first, second, "Restart must replace the process");
            println!("Verified start, repeated start, and restart: PID {first} -> {second}");
            Ok(())
        })();
        let cleanup = stop_gods_eye();
        result.expect("restart verification");
        cleanup.expect("stop test instance");
        assert!(!port_open(4173), "Stop must release the port");
        stop_gods_eye().expect("repeated stop");
        println!("Verified stop, port release, and repeated stop");
    }
}
