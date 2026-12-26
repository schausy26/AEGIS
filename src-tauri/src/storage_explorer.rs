use serde::Serialize;
use std::fs;
use std::path::Path;
use std::os::unix::fs::MetadataExt;

const MAX_ENTRIES: usize = 500;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ExplorerEntry {
    name: String,
    path: String,
    is_directory: bool,
    size_bytes: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ExplorerResult {
    root: String,
    entries: Vec<ExplorerEntry>,
    scanned_entries: usize,
    truncated: bool,
}

fn allowed_root(drive: &str) -> Result<&'static str, String> {
    match drive {
        "core" => Ok("/Volumes/AEGIS-CORE"),
        "vault" => Ok("/Volumes/AEGIS-VAULT"),
        _ => Err("Unknown storage volume".into()),
    }
}

#[tauri::command]
pub fn scan_storage_folder(
    drive: String,
    relative_path: String,
) -> Result<ExplorerResult, String> {
    crate::storage_identity::verify_drive(&drive)?;
    let root = Path::new(allowed_root(&drive)?);

    if !root.is_dir() {
        return Err("External storage volume is unavailable".into());
    }

    // Reject traversals before resolving the requested directory.
    let requested = Path::new(&relative_path);
    if requested.components().any(|component| {
        !matches!(component, std::path::Component::Normal(_))
    }) && !relative_path.is_empty() {
        return Err("Invalid relative path".into());
    }

    let root_canonical = root.canonicalize()
        .map_err(|e| e.to_string())?;
    let folder = if relative_path.is_empty() {
        root_canonical.clone()
    } else {
        root_canonical.join(requested)
            .canonicalize()
            .map_err(|e| e.to_string())?
    };

    if !folder.starts_with(&root_canonical) {
        return Err("Requested path is outside the selected volume".into());
    }

    let root_device = fs::metadata(&root_canonical)
        .map_err(|e| e.to_string())?
        .dev();

    if fs::metadata(&folder).map_err(|e| e.to_string())?.dev()
        != root_device
    {
        return Err("Cross-volume navigation is blocked".into());
    }

    let mut entries = Vec::new();
    let mut pending = vec![folder.clone()];
    let mut scanned = 0usize;
    let mut truncated = false;

    while let Some(current) = pending.pop() {
        let iterator = fs::read_dir(&current)
            .map_err(|e| e.to_string())?;

        for item in iterator {
            if scanned >= MAX_ENTRIES {
                truncated = true;
                break;
            }

            let item = match item {
                Ok(item) => item,
                Err(_) => continue,
            };

            let path = item.path();

            let name = item.file_name().to_string_lossy().to_string();
            if name.starts_with(".") {
                continue;
            }

            let metadata = match fs::symlink_metadata(&path) {
                Ok(metadata) => metadata,
                Err(_) => continue,
            };

            // Do not follow symbolic links or leave this filesystem.
            if metadata.file_type().is_symlink()
                || metadata.dev() != root_device
            {
                continue;
            }

            if !metadata.is_dir() && !metadata.is_file() {
                continue;
            }

            scanned += 1;

            entries.push(ExplorerEntry {
                name: item.file_name().to_string_lossy().to_string(),
                path: path.strip_prefix(&root_canonical)
                    .unwrap_or(&path)
                    .to_string_lossy()
                    .to_string(),
                is_directory: metadata.is_dir(),
                size_bytes: if metadata.is_file() {
                    metadata.len()
                } else {
                    0
                },
            });


        }

        if truncated {
            break;
        }
    }

    entries.sort_by(|a, b| {
        b.is_directory.cmp(&a.is_directory)
            .then_with(|| a.name.to_lowercase().cmp(&b.name.to_lowercase()))
    });

    Ok(ExplorerResult {
        root: folder.to_string_lossy().to_string(),
        entries,
        scanned_entries: scanned,
        truncated,
    })
}
