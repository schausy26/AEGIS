use std::process::Command;

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BatteryStats {
    pub percentage: u8,
    pub power_source: String,
    pub status: String,
    pub time_remaining: Option<String>,
}

#[tauri::command]
pub fn get_battery_stats() -> Result<BatteryStats, String> {
    let output = Command::new("/usr/bin/pmset")
        .args(["-g", "batt"])
        .output()
        .map_err(|e| format!("Battery query failed: {e}"))?;

    if !output.status.success() {
        return Err("macOS battery query failed".into());
    }

    let text = String::from_utf8_lossy(&output.stdout);
    let mut lines = text.lines();

    let source_line = lines.next().unwrap_or("");
    let power_source = if source_line.contains("AC Power") {
        "AC Power"
    } else if source_line.contains("Battery Power") {
        "Battery"
    } else {
        "Unknown"
    };

    let battery_line = lines
        .find(|line| line.contains("InternalBattery") && line.contains('%'))
        .ok_or("No internal battery found")?;

    let percentage = battery_line
        .split('%')
        .next()
        .and_then(|part| part.split_whitespace().last())
        .and_then(|part| part.parse::<u8>().ok())
        .ok_or("Unable to read battery percentage")?;

    let fields: Vec<&str> = battery_line.split(';').collect();

    let status = fields
        .get(1)
        .map(|s| s.trim().to_string())
        .unwrap_or_else(|| "unknown".into());

    let time_remaining = fields
        .get(2)
        .and_then(|s| s.trim().split_whitespace().next())
        .filter(|s| s.contains(':'))
        .map(|s| s.to_string());

    Ok(BatteryStats {
        percentage,
        power_source: power_source.to_string(),
        status,
        time_remaining,
    })
}
