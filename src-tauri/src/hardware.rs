use std::process::Command;

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct HardwareInfo {
    processor: String,
    performance_cores: Option<u32>,
    efficiency_cores: Option<u32>,
    cycle_count: Option<u32>,
    design_capacity_mah: Option<u32>,
    maximum_capacity_mah: Option<u32>,
    estimated_battery_health_percent: Option<f64>,
    permanent_failure_status: Option<u32>,
}

fn run(program: &str, args: &[&str]) -> Option<String> {
    let result = Command::new(program).args(args).output().ok()?;
    if !result.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&result.stdout).trim().to_string())
}

fn sysctl_value(key: &str) -> Option<String> {
    run("/usr/sbin/sysctl", &["-n", key])
}

fn read_integer(text: &str, key: &str) -> Option<u32> {
    let prefix = format!("\"{key}\" = ");
    text.lines().find_map(|line| {
        line.trim()
            .strip_prefix(&prefix)?
            .trim()
            .parse::<u32>()
            .ok()
    })
}

#[tauri::command]
pub fn get_hardware_info() -> HardwareInfo {
    let processor =
        sysctl_value("machdep.cpu.brand_string").unwrap_or_else(|| "Unknown processor".to_string());

    let performance_cores =
        sysctl_value("hw.perflevel0.physicalcpu").and_then(|value| value.parse().ok());

    let efficiency_cores =
        sysctl_value("hw.perflevel1.physicalcpu").and_then(|value| value.parse().ok());

    let battery = run(
        "/usr/sbin/ioreg",
        &["-r", "-c", "AppleSmartBattery", "-d", "1"],
    )
    .unwrap_or_default();

    let cycle_count = read_integer(&battery, "CycleCount");
    let design_capacity_mah = read_integer(&battery, "DesignCapacity");
    let maximum_capacity_mah = read_integer(&battery, "AppleRawMaxCapacity");
    let permanent_failure_status = read_integer(&battery, "PermanentFailureStatus");

    let estimated_battery_health_percent = match (design_capacity_mah, maximum_capacity_mah) {
        (Some(design), Some(maximum)) if design > 0 => Some(maximum as f64 * 100.0 / design as f64),
        _ => None,
    };

    HardwareInfo {
        processor,
        performance_cores,
        efficiency_cores,
        cycle_count,
        design_capacity_mah,
        maximum_capacity_mah,
        estimated_battery_health_percent,
        permanent_failure_status,
    }
}
