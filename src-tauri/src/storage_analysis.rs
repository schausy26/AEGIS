use serde::Serialize;
use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::Path;
use std::time::{Duration, Instant};
use sysinfo::Disks;

const MAX_ENTRIES: usize = 20_000;
const MAX_DEPTH: usize = 12;
const MAX_DURATION: Duration = Duration::from_secs(5);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderSize {
    name: String,
    relative_path: String,
    size_bytes: u64,
    is_directory: bool,
    complete: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct AnalysisResult {
    folders: Vec<FolderSize>,
    scanned_entries: usize,
    complete: bool,
    warning: Option<String>,
}

fn analyze(drive: String, relative_path: String) -> Result<AnalysisResult, String> {
    crate::storage_identity::verify_drive(&drive)?;
    let root = match drive.as_str() {
        "core" => Path::new("/Volumes/AEGIS-CORE"),
        "vault" => Path::new("/Volumes/AEGIS-VAULT"),
        _ => return Err("Unknown drive".into()),
    };

    let disks = Disks::new_with_refreshed_list();
    if !disks.iter().any(|d| d.mount_point() == root) {
        return Err("Selected drive is not mounted".into());
    }

    let mut folder = root.to_path_buf();

    if !relative_path.is_empty() {
        for component in Path::new(&relative_path).components() {
            if let std::path::Component::Normal(name) = component {
                folder.push(name);
                if fs::symlink_metadata(&folder)
                    .map_err(|e| e.to_string())?
                    .file_type()
                    .is_symlink()
                {
                    return Err("Symbolic-link navigation blocked".into());
                }
            } else {
                return Err("Invalid folder path".into());
            }
        }
    }

    let root = root.canonicalize().map_err(|e| e.to_string())?;
    let folder = folder.canonicalize().map_err(|e| e.to_string())?;

    if !folder.starts_with(&root) {
        return Err("Folder is outside selected drive".into());
    }

    let device = fs::metadata(&root).map_err(|e| e.to_string())?.dev();
    let folder_meta = fs::metadata(&folder).map_err(|e| e.to_string())?;
    if !folder_meta.is_dir() || folder_meta.dev() != device {
        return Err("Folder is unavailable or on another filesystem".into());
    }

    let start = Instant::now();
    let mut scanned = 0usize;
    let mut folders = Vec::new();
    let mut complete = true;

    let direct = fs::read_dir(&folder).map_err(|e| e.to_string())?;

    for item in direct {
        if scanned >= MAX_ENTRIES || start.elapsed() >= MAX_DURATION {
            complete = false;
            break;
        }

        let item = match item {
            Ok(v) => v,
            Err(_) => {
                complete = false;
                continue;
            }
        };
        let path = item.path();
        let name = item.file_name().to_string_lossy().to_string();

        if name.starts_with('.') {
            continue;
        }

        let meta = match fs::symlink_metadata(&path) {
            Ok(v) => v,
            Err(_) => {
                complete = false;
                continue;
            }
        };

        if meta.file_type().is_symlink() || meta.dev() != device {
            continue;
        }
        if !meta.is_dir() && !meta.is_file() {
            continue;
        }

        scanned += 1;
        let is_directory = meta.is_dir();
        let mut bytes = if meta.is_file() { meta.len() } else { 0 };
        let mut item_complete = true;

        if is_directory {
            let mut stack = vec![(path.clone(), 1usize)];

            while let Some((current, depth)) = stack.pop() {
                if scanned >= MAX_ENTRIES || start.elapsed() >= MAX_DURATION {
                    item_complete = false;
                    complete = false;
                    break;
                }
                if depth > MAX_DEPTH {
                    item_complete = false;
                    complete = false;
                    continue;
                }

                let contents = match fs::read_dir(&current) {
                    Ok(v) => v,
                    Err(_) => {
                        item_complete = false;
                        complete = false;
                        continue;
                    }
                };

                for child in contents {
                    if scanned >= MAX_ENTRIES || start.elapsed() >= MAX_DURATION {
                        item_complete = false;
                        complete = false;
                        break;
                    }

                    let child = match child {
                        Ok(v) => v,
                        Err(_) => {
                            item_complete = false;
                            complete = false;
                            continue;
                        }
                    };
                    let child_meta = match fs::symlink_metadata(child.path()) {
                        Ok(v) => v,
                        Err(_) => {
                            item_complete = false;
                            complete = false;
                            continue;
                        }
                    };

                    if child_meta.file_type().is_symlink()
                        || child_meta.dev() != device
                    {
                        continue;
                    }

                    scanned += 1;

                    if child_meta.is_file() {
                        bytes = bytes.saturating_add(child_meta.len());
                    } else if child_meta.is_dir() {
                        stack.push((child.path(), depth + 1));
                    }
                }
            }
        }

        folders.push(FolderSize {
            name,
            relative_path: path.strip_prefix(&root)
                .unwrap_or(&path)
                .to_string_lossy()
                .to_string(),
            size_bytes: bytes,
            is_directory,
            complete: item_complete,
        });
    }

    folders.sort_by(|a, b| b.size_bytes.cmp(&a.size_bytes));

    Ok(AnalysisResult {
        folders,
        scanned_entries: scanned,
        complete,
        warning: if complete {
            None
        } else {
            Some("Partial results: scan reached a limit or some files were inaccessible".into())
        },
    })
}

#[tauri::command]
pub async fn analyze_storage_folder(
    drive: String,
    relative_path: String,
) -> Result<AnalysisResult, String> {
    tauri::async_runtime::spawn_blocking(move || analyze(drive, relative_path))
        .await
        .map_err(|e| e.to_string())?
}
