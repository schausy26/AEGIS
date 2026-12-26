use std::process::Command;

#[tauri::command]
pub fn run_automation(action_id: &str) -> Result<String, String> {
    // Only these predefined Lua expressions can be executed.
    // The frontend cannot supply arbitrary Lua or shell commands.
    let expression = match action_id {
        "launcher" => "return aegisRunAction('launcher')",
        "development" => "return aegisRunAction('development')",
        "window_left" => "return aegisRunAction('window_left')",
        "window_right" => "return aegisRunAction('window_right')",
        "window_maximize" => "return aegisRunAction('window_maximize')",
        "gods_eye_view" => "return aegisRunAction('gods_eye_view')",
        _ => return Err("Automation is not on the approved list".into()),
    };

    let output = Command::new("/opt/homebrew/bin/hs")
        .args(["-c", expression])
        .output()
        .map_err(|e| format!("Cannot contact Hammerspoon: {e}"))?;

    let stdout = String::from_utf8_lossy(&output.stdout).trim().to_owned();
    let stderr = String::from_utf8_lossy(&output.stderr).trim().to_owned();

    if !output.status.success() {
        return Err(format!(
            "Hammerspoon command failed: {}",
            if stderr.is_empty() { &stdout } else { &stderr }
        ));
    }

    if stdout.starts_with("ERROR:") {
        return Err(stdout);
    }

    if !stdout.starts_with("OK:") {
        return Err(format!("Unexpected Hammerspoon response: {stdout}"));
    }

    Ok(stdout)
}
