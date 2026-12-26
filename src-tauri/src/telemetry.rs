use std::sync::Mutex;
use std::time::Instant;
use sysinfo::{Disks, Networks, System};
use tauri::State;

struct Telemetry {
    system: System,
    networks: Networks,
    previous_sample: Instant,
    previous_interface: Option<String>,
}

pub(crate) struct TelemetryState(Mutex<Telemetry>);

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct SystemStats {
    cpu_percent: f32,
    cpu_cores: Vec<f32>,
    memory_used_gb: f64,
    memory_total_gb: f64,
    memory_percent: f64,
    disk_used_gb: f64,
    disk_total_gb: f64,
    disk_percent: f64,
    network_interface: Option<String>,
    network_received_bytes: Option<u64>,
    network_transmitted_bytes: Option<u64>,
    sample_seconds: f64,
}

#[tauri::command]
pub(crate) fn get_system_stats(
    state: State<'_, TelemetryState>,
    recorder: State<'_, crate::recorder::Recorder>,
) -> Result<SystemStats, String> {
    let result = sample(&state);
    if let Ok(ref stats) = result {
        recorder.interface(stats.network_interface.as_deref())?;
        recorder.telemetry(&format!(
            "CPU {:.1}%; memory {:.1}%; root filesystem {}",
            stats.cpu_percent,
            stats.memory_percent,
            if stats.disk_total_gb > 0.0 {
                format!("{:.1}%", stats.disk_percent)
            } else {
                "unavailable".into()
            }
        ))?;
    }
    result
}

fn sample(state: &TelemetryState) -> Result<SystemStats, String> {
    let mut telemetry = state.0.lock().map_err(|e| e.to_string())?;
    if telemetry.previous_sample.elapsed() < sysinfo::MINIMUM_CPU_UPDATE_INTERVAL {
        return Err("CPU counters warming up; waiting for a complete sample".into());
    }

    telemetry.system.refresh_cpu_usage();
    telemetry.system.refresh_memory();
    telemetry.networks.refresh(true);

    let sample_seconds = telemetry.previous_sample.elapsed().as_secs_f64();
    telemetry.previous_sample = Instant::now();

    let cpus = telemetry.system.cpus();
    if cpus.is_empty() {
        return Err("CPU counters unavailable".into());
    }
    let cpu_percent = { cpus.iter().map(|cpu| cpu.cpu_usage()).sum::<f32>() / cpus.len() as f32 };

    let memory_used = telemetry.system.used_memory();
    let memory_total = telemetry.system.total_memory();

    let disks = Disks::new_with_refreshed_list();
    let root_disk = disks
        .iter()
        .find(|disk| disk.mount_point().to_string_lossy() == "/");

    let (disk_total, disk_available) = match root_disk {
        Some(disk) => (disk.total_space(), disk.available_space()),
        None => (0, 0),
    };

    // Find the current default-route network interface on macOS.
    let primary_interface = std::process::Command::new("/sbin/route")
        .args(["-n", "get", "default"])
        .output()
        .ok()
        .filter(|result| result.status.success())
        .and_then(|result| {
            let output = String::from_utf8_lossy(&result.stdout);
            output
                .lines()
                .find_map(|line| line.trim().strip_prefix("interface:"))
                .map(|name| name.trim().to_string())
        });

    // Monitor only the primary interface, avoiding aggregation
    // across loopback, tunnels and other virtual interfaces.
    let primary_network = primary_interface.as_ref().and_then(|name| {
        telemetry
            .networks
            .iter()
            .find(|(interface, _)| *interface == name)
            .map(|(_, network)| network)
    });

    let continuous = telemetry.previous_interface == primary_interface;
    let network_received = primary_network
        .filter(|_| continuous)
        .map(|network| network.received());

    let network_transmitted = primary_network
        .filter(|_| continuous)
        .map(|network| network.transmitted());

    const GB: f64 = 1_073_741_824.0;

    let cpu_cores: Vec<f32> = cpus.iter().map(|cpu| cpu.cpu_usage()).collect();

    telemetry.previous_interface = primary_interface.clone();

    Ok(SystemStats {
        cpu_percent,
        cpu_cores,
        memory_used_gb: memory_used as f64 / GB,
        memory_total_gb: memory_total as f64 / GB,
        memory_percent: if memory_total > 0 {
            memory_used as f64 * 100.0 / memory_total as f64
        } else {
            0.0
        },
        disk_used_gb: disk_total.saturating_sub(disk_available) as f64 / GB,
        disk_total_gb: disk_total as f64 / GB,
        disk_percent: if disk_total > 0 {
            disk_total.saturating_sub(disk_available) as f64 * 100.0 / disk_total as f64
        } else {
            0.0
        },
        network_interface: primary_interface,
        network_received_bytes: network_received,
        network_transmitted_bytes: network_transmitted,
        sample_seconds,
    })
}

pub(crate) fn initial_state() -> TelemetryState {
    let mut system = System::new();
    system.refresh_cpu_usage();
    TelemetryState(Mutex::new(Telemetry {
        system,
        networks: Networks::new_with_refreshed_list(),
        previous_sample: Instant::now(),
        previous_interface: None,
    }))
}

#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn live_sample_is_bounded_and_matches_host() {
        let state = initial_state();
        assert!(sample(&state).is_err());
        std::thread::sleep(sysinfo::MINIMUM_CPU_UPDATE_INTERVAL);
        let sample = sample(&state).expect("live macOS sample");
        assert!(!sample.cpu_cores.is_empty());
        assert!((0.0..=100.0).contains(&sample.cpu_percent));
        assert!(sample.memory_total_gb > 0.0);
        assert!(sample.memory_used_gb <= sample.memory_total_gb);
        assert!(sample.sample_seconds > 0.0);
        println!(
            "LIVE CPU={:.1}% cores={} RAM={:.2}/{:.2}GiB disk={:.1}/{:.1}GiB interface={:?}",
            sample.cpu_percent,
            sample.cpu_cores.len(),
            sample.memory_used_gb,
            sample.memory_total_gb,
            sample.disk_used_gb,
            sample.disk_total_gb,
            sample.network_interface
        );
    }
}
