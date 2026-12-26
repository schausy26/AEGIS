use serde::Serialize;
use std::collections::BTreeMap;
use std::fs;
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};
use sysinfo::Disks;

const MAX_FILES: usize = 30_000;
const MAX_SECONDS: u64 = 8;
const MAX_DEPTH: usize = 16;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FileCategory {
    name: String,
    bytes: u64,
    count: usize,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct FileTypeReport {
    categories: Vec<FileCategory>,
    files_scanned: usize,
    total_bytes: u64,
    complete: bool,
}

fn category(extension: &str) -> &'static str {
    match extension {
        "rs" | "ts" | "tsx" | "js" | "jsx" | "py" |
        "html" | "css" | "json" | "toml" | "swift" |
        "c" | "cpp" | "h" | "sh" => "Development",
        
        "app" | "dmg" | "pkg" | "exe" =>
            "Applications & Installers",

        "dll" | "dylib" | "so" | "a" | "o" |
        "rlib" | "rmeta" | "d" | "bc" =>
            "Build Artifacts",

        "zip" | "7z" | "rar" | "tar" | "gz" |
        "xz" | "zst" => "Archives",

        "jpg" | "jpeg" | "png" | "webp" | "gif" |
        "heic" | "tiff" | "svg" => "Images",

        "mp4" | "mov" | "mkv" | "avi" | "webm" =>
            "Video",

        "mp3" | "wav" | "flac" | "aiff" | "m4a" |
        "ogg" | "mid" | "midi" => "Audio",

        "pdf" | "doc" | "docx" | "txt" |
        "rtf" | "pages" | "md" | "csv" |
        "xlsx" | "pptx" => "Documents",

        "db" | "sqlite" | "sqlite3" | "parquet" |
        "bin" | "safetensors" | "gguf" => "Models & Data",

        _ => "Other",
    }
}

fn scan(drive: String, relative_path: String) -> Result<FileTypeReport, String> {
    crate::storage_identity::verify_drive(&drive)?;
    let root = match drive.as_str() {
        "core" => Path::new("/Volumes/AEGIS-CORE"),
        "vault" => Path::new("/Volumes/AEGIS-VAULT"),
        _ => return Err("Unknown drive".into()),
    };

    let disks = Disks::new_with_refreshed_list();
    if !disks.iter().any(|disk| disk.mount_point() == root) {
        return Err("Drive is not mounted".into());
    }

    let root = root.canonicalize().map_err(|e| e.to_string())?;
    let device = fs::metadata(&root).map_err(|e| e.to_string())?.dev();

    let mut folder = root.clone();
    for component in Path::new(&relative_path).components() {
        match component {
            std::path::Component::Normal(name) => {
                folder.push(name);
                let meta = fs::symlink_metadata(&folder)
                    .map_err(|e| e.to_string())?;
                if meta.file_type().is_symlink() {
                    return Err("Symbolic links are not allowed".into());
                }
            },
            _ => return Err("Invalid folder path".into()),
        }
    }

    if !folder.is_dir() ||
        fs::metadata(&folder).map_err(|e| e.to_string())?.dev() != device {
        return Err("Invalid storage directory".into());
    }

    let start = Instant::now();
    let mut pending: Vec<(PathBuf, usize)> = vec![(folder, 0)];
    let mut totals: BTreeMap<String, (u64, usize)> = BTreeMap::new();

    let mut files = 0usize;
    let mut total_bytes = 0u64;
    let mut complete = true;

    while let Some((current, depth)) = pending.pop() {
        if files >= MAX_FILES || start.elapsed() >= Duration::from_secs(MAX_SECONDS) {
            complete = false;
            break;
        }

        let contents = match fs::read_dir(current) {
            Ok(contents) => contents,
            Err(_) => {
                complete = false;
                continue;
            }
        };

        for child in contents {
            if files >= MAX_FILES || start.elapsed() >= Duration::from_secs(MAX_SECONDS) {
                complete = false;
                break;
            }

            let child = match child {
                Ok(child) => child,
                Err(_) => {
                    complete = false;
                    continue;
                }
            };

            if child.file_name().to_string_lossy().starts_with('.') {
                continue;
            }

            let path = child.path();
            let metadata = match fs::symlink_metadata(&path) {
                Ok(meta) => meta,
                Err(_) => {
                    complete = false;
                    continue;
                }
            };

            if metadata.file_type().is_symlink() || metadata.dev() != device {
                continue;
            }

            if metadata.is_dir() {
                if depth < MAX_DEPTH {
                    pending.push((path, depth + 1));
                } else {
                    complete = false;
                }
            } else if metadata.is_file() {
                files += 1;
                let size = metadata.len();
                total_bytes = total_bytes.saturating_add(size);

                let extension = path.extension()
                    .and_then(|s| s.to_str())
                    .unwrap_or("")
                    .to_ascii_lowercase();

                let name = category(&extension).to_string();
                let entry = totals.entry(name).or_insert((0, 0));
                entry.0 = entry.0.saturating_add(size);
                entry.1 += 1;
            }
        }
    }

    let mut categories: Vec<FileCategory> = totals
        .into_iter()
        .map(|(name, (bytes, count))| FileCategory {
            name,
            bytes,
            count,
        })
        .collect();

    categories.sort_by(|a, b| b.bytes.cmp(&a.bytes));

    Ok(FileTypeReport {
        categories,
        files_scanned: files,
        total_bytes,
        complete,
    })
}

#[tauri::command]
pub async fn analyze_file_types(
    drive: String,
    relative_path: String,
) -> Result<FileTypeReport, String> {
    tauri::async_runtime::spawn_blocking(move || scan(drive, relative_path))
        .await
        .map_err(|e| e.to_string())?
}
