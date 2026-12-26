use std::path::Path;
use std::process::Command;

pub fn verify_drive(drive: &str) -> Result<(), String> {
    let (mount, expected) = match drive {
        "core" => (
            "/Volumes/AEGIS-CORE",
            "1E525B6B-526B-4B64-A384-CC66AE42A19B",
        ),
        "vault" => (
            "/Volumes/AEGIS-VAULT",
            "260C21E4-FAA2-4916-A694-41CF703D3577",
        ),
        _ => return Err("Unknown AEGIS drive".into()),
    };

    let output = Command::new("/usr/sbin/diskutil")
        .args(["info", mount])
        .output()
        .map_err(|e| e.to_string())?;

    if !output.status.success() {
        return Err(format!("{} is not available", mount));
    }

    let stdout = String::from_utf8_lossy(&output.stdout);

    let actual = stdout.lines().find_map(|line| {
        line.trim()
            .strip_prefix("Volume UUID:")
            .map(str::trim)
    });

    if actual != Some(expected) {
        return Err("AEGIS drive identity verification failed".into());
    }

    if !Path::new(mount).is_dir() {
        return Err("AEGIS drive is not mounted".into());
    }

    Ok(())
}
