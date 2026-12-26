use std::path::Path;
use std::process::Command;
use sysinfo::Disks;

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DriveStatus {
    id: &'static str,
    name: &'static str,
    role: &'static str,
    mount_point: &'static str,
    mounted: bool,
    identity_verified: bool,
    volume_uuid: Option<String>,
    total_bytes: u64,
    used_bytes: u64,
    available_bytes: u64,
    usage_percent: f64,
}

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StorageStatus {
    drives: Vec<DriveStatus>,
    warnings: Vec<String>,
}

fn inspect_drive(
    disks: &Disks,
    id: &'static str,
    name: &'static str,
    role: &'static str,
    mount_point: &'static str,
) -> DriveStatus {
    let disk = disks
        .iter()
        .find(|disk| disk.mount_point() == Path::new(mount_point));

    let expected_uuid = match id {
        "internal" => "E101BEF1-7D98-412A-B39C-23D519F0D0F8",
        "core" => "1E525B6B-526B-4B64-A384-CC66AE42A19B",
        "vault" => "260C21E4-FAA2-4916-A694-41CF703D3577",
        _ => "",
    };

    let volume_uuid = if disk.is_some() {
        Command::new("/usr/sbin/diskutil")
            .args(["info", mount_point])
            .output()
            .ok()
            .filter(|result| result.status.success())
            .and_then(|result| {
                String::from_utf8_lossy(&result.stdout)
                    .lines()
                    .find_map(|line| {
                        line.trim()
                            .strip_prefix("Volume UUID:")
                            .map(|uuid| uuid.trim().to_string())
                    })
            })
    } else {
        None
    };

    let identity_verified = volume_uuid
        .as_deref()
        .is_some_and(|uuid| uuid.eq_ignore_ascii_case(expected_uuid));

    let (mounted, total, available) = match disk {
        Some(disk) => (
            true,
            disk.total_space(),
            disk.available_space(),
        ),
        None => (false, 0, 0),
    };

    let used = total.saturating_sub(available);
    let percent = if total > 0 {
        used as f64 / total as f64 * 100.0
    } else {
        0.0
    };

    DriveStatus {
        id,
        name,
        role,
        mount_point,
        mounted,
        identity_verified,
        volume_uuid,
        total_bytes: total,
        used_bytes: used,
        available_bytes: available,
        usage_percent: percent,
    }
}

#[tauri::command]
pub fn get_storage_status() -> StorageStatus {
    let disks = Disks::new_with_refreshed_list();

    let drives = vec![
        inspect_drive(
            &disks,
            "internal",
            "Macintosh HD",
            "System and applications",
            "/System/Volumes/Data",
        ),
        inspect_drive(
            &disks,
            "core",
            "AEGIS-CORE",
            "Active development and AI",
            "/Volumes/AEGIS-CORE",
        ),
        inspect_drive(
            &disks,
            "vault",
            "AEGIS-VAULT",
            "Backups and archives",
            "/Volumes/AEGIS-VAULT",
        ),
    ];

    let warnings = drives
        .iter()
        .filter_map(|drive| {
            if !drive.mounted {
                Some(format!("{} is not mounted", drive.name))
            } else if !drive.identity_verified {
                Some(format!("{} volume identity could not be verified", drive.name))
            } else {
                None
            }
        })
        .collect();

    StorageStatus { drives, warnings }
}
