use std::process::Command;

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct MemoryDiagnostics {
    pub swap_used_gb: Option<f64>,
    pub swap_total_gb: Option<f64>,
    pub compressed_gb: Option<f64>,
    pub free_percentage: Option<f64>,
}

fn output(program: &str, args: &[&str]) -> Result<String, String> {
    let result = Command::new(program)
        .args(args)
        .output()
        .map_err(|e| e.to_string())?;

    if !result.status.success() {
        return Err(format!("{program} exited unsuccessfully"));
    }

    Ok(String::from_utf8_lossy(&result.stdout).into_owned())
}

fn mb_value(text: &str, key: &str) -> Option<f64> {
    let section = text.split(key).nth(1)?;
    let token = section.split_whitespace().next()?;
    token.trim_end_matches('M').parse::<f64>().ok()
}

fn vm_pages(text: &str, key: &str) -> Option<f64> {
    let line = text.lines().find(|l| l.trim_start().starts_with(key))?;
    line.split(':')
        .nth(1)?
        .trim()
        .trim_end_matches('.')
        .parse::<f64>()
        .ok()
}

#[tauri::command]
pub fn get_memory_diagnostics() -> Result<MemoryDiagnostics, String> {
    let swap = output("/usr/sbin/sysctl", &["vm.swapusage"])?;
    let vm = output("/usr/bin/vm_stat", &[])?;
    let pressure = output("/usr/bin/memory_pressure", &[])?;

    let page_size = vm
        .lines()
        .next()
        .and_then(|line| line.split("page size of ").nth(1))
        .and_then(|part| part.split_whitespace().next())
        .and_then(|value| value.parse::<f64>().ok())
        .unwrap_or(16384.0);

    let swap_used_gb = mb_value(&swap, "used = ").map(|mb| mb / 1024.0);

    let swap_total_gb = mb_value(&swap, "total = ").map(|mb| mb / 1024.0);

    let compressed_gb = vm_pages(&vm, "Pages occupied by compressor:")
        .map(|pages| pages * page_size / 1_073_741_824.0);

    let free_percentage = pressure
        .lines()
        .find(|line| line.contains("System-wide memory free percentage:"))
        .and_then(|line| line.split(':').nth(1))
        .and_then(|value| value.trim().trim_end_matches('%').parse::<f64>().ok());

    Ok(MemoryDiagnostics {
        swap_used_gb,
        swap_total_gb,
        compressed_gb,
        free_percentage,
    })
}
