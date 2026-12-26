use std::path::PathBuf;
use std::process::Command;

#[tauri::command]
pub fn launch_application(app_id: &str) -> Result<(), String> {
    let path = match app_id {
        "claude" => PathBuf::from("/Applications/Claude.app"),
        "safari" => PathBuf::from("/Applications/Safari.app"),
        "reaper" => PathBuf::from("/Applications/REAPER.app"),
        "gods-eye-view" => {
            let home = std::env::var_os("HOME")
                .ok_or("Home directory unavailable")?;
            PathBuf::from(home)
                .join("Applications/God's Eye View.app")
        }
        _ => return Err("Application is not on the approved list".into()),
    };

    if !path.is_dir() {
        return Err(format!("Application not found: {}", path.display()));
    }

    let status = Command::new("/usr/bin/open")
        .arg("-a")
        .arg(&path)
        .status()
        .map_err(|e| format!("Unable to launch application: {e}"))?;

    if !status.success() {
        return Err(format!("macOS could not open: {}", path.display()));
    }

    Ok(())
}
