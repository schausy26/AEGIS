use serde::Serialize;
use sha2::{Digest, Sha256};
use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::{Read, BufReader};
use std::os::unix::fs::MetadataExt;
use std::path::{Path, PathBuf};
use std::time::{Duration, Instant};
use sysinfo::Disks;

const MAX_ENTRIES: usize = 20_000;
const MAX_DEPTH: usize = 16;
const MAX_HASH_BYTES: u64 = 1024 * 1024 * 1024;
const MAX_DURATION: Duration = Duration::from_secs(12);

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct DuplicateGroup {
    size_bytes: u64,
    files: Vec<String>,
    sha256: String,
    potential_savings_bytes: u64,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DuplicateReport {
    groups: Vec<DuplicateGroup>,
    files_examined: usize,
    files_hashed: usize,
    bytes_hashed: u64,
    potential_savings_bytes: u64,
    complete: bool,
}

fn hash_file(path: &Path) -> Result<String, String> {
    let file = File::open(path).map_err(|e| e.to_string())?;
    let mut reader = BufReader::new(file);
    let mut hasher = Sha256::new();
    let mut buffer = [0u8; 65536];

    loop {
        let count = reader.read(&mut buffer).map_err(|e| e.to_string())?;
        if count == 0 { break; }
        hasher.update(&buffer[..count]);
    }

    let digest = hasher.finalize();
    Ok(digest.iter().map(|byte| format!("{byte:02x}")).collect())
}

fn scan(drive: String, relative_path: String) -> Result<DuplicateReport, String> {
    crate::storage_identity::verify_drive(&drive)?;
    let root = match drive.as_str() {
        "core" => Path::new("/Volumes/AEGIS-CORE"),
        "vault" => Path::new("/Volumes/AEGIS-VAULT"),
        _ => return Err("Unknown drive".into()),
    };

    let disks = Disks::new_with_refreshed_list();
    if !disks.iter().any(|disk| disk.mount_point() == root) {
        return Err("Selected drive is not mounted".into());
    }

    let root = root.canonicalize().map_err(|e| e.to_string())?;
    let device = fs::metadata(&root).map_err(|e| e.to_string())?.dev();
    let mut selected = root.clone();

    for component in Path::new(&relative_path).components() {
        match component {
            std::path::Component::Normal(name) => {
                selected.push(name);
                let metadata = fs::symlink_metadata(&selected)
                    .map_err(|e| e.to_string())?;
                if metadata.file_type().is_symlink() {
                    return Err("Symbolic-link navigation blocked".into());
                }
            }
            _ => return Err("Invalid relative path".into()),
        }
    }

    if !selected.is_dir() ||
       fs::metadata(&selected).map_err(|e| e.to_string())?.dev() != device {
        return Err("Selected folder is unavailable".into());
    }

    let started = Instant::now();
    let mut stack: Vec<(PathBuf, usize)> = vec![(selected, 0)];
    let mut by_size: HashMap<u64, Vec<PathBuf>> = HashMap::new();
    let mut examined = 0;
    let mut complete = true;

    'walk: while let Some((directory, depth)) = stack.pop() {
        if examined >= MAX_ENTRIES || started.elapsed() >= MAX_DURATION {
            complete = false;
            break;
        }

        let children = match fs::read_dir(directory) {
            Ok(children) => children,
            Err(_) => { complete = false; continue; }
        };

        for child in children {
            if examined >= MAX_ENTRIES || started.elapsed() >= MAX_DURATION {
                complete = false;
                break 'walk;
            }

            let child = match child {
                Ok(child) => child,
                Err(_) => { complete = false; continue; }
            };
            let path = child.path();
            let metadata = match fs::symlink_metadata(&path) {
                Ok(metadata) => metadata,
                Err(_) => { complete = false; continue; }
            };

            if metadata.file_type().is_symlink() || metadata.dev() != device {
                continue;
            }

            examined += 1;

            if metadata.is_dir() {
                if depth < MAX_DEPTH {
                    stack.push((path, depth + 1));
                } else {
                    complete = false;
                }
            } else if metadata.is_file() && metadata.len() > 0 {
                by_size.entry(metadata.len()).or_default().push(path);
            }
        }
    }

    let mut candidates: Vec<(u64, Vec<PathBuf>)> = by_size.into_iter()
        .filter(|(_, paths)| paths.len() > 1)
        .collect();
    candidates.sort_by_key(|(size, _)| *size);

    let mut groups = Vec::new();
    let mut files_hashed = 0;
    let mut bytes_hashed = 0u64;
    let mut seen_inodes = HashSet::new();

    'hashing: for (size, paths) in candidates {
        let mut hashes: HashMap<String, Vec<String>> = HashMap::new();

        for path in paths {
            if started.elapsed() >= MAX_DURATION ||
               size > MAX_HASH_BYTES.saturating_sub(bytes_hashed) {
                complete = false;
                break 'hashing;
            }

            let metadata = match fs::symlink_metadata(&path) {
                Ok(metadata) => metadata,
                Err(_) => { complete = false; continue; }
            };

            if !metadata.is_file() || metadata.dev() != device ||
               metadata.len() != size {
                complete = false;
                continue;
            }

            // Hard links are the same inode, not independent copies.
            if !seen_inodes.insert((metadata.dev(), metadata.ino())) {
                continue;
            }

            match hash_file(&path) {
                Ok(hash) => {
                    files_hashed += 1;
                    bytes_hashed += size;
                    let display = path.strip_prefix(&root)
                        .unwrap_or(&path)
                        .to_string_lossy()
                        .to_string();
                    hashes.entry(hash).or_default().push(display);
                }
                Err(_) => complete = false,
            }
        }

        for (hash, files) in hashes {
            if files.len() > 1 {
                let savings = size.saturating_mul((files.len() - 1) as u64);
                groups.push(DuplicateGroup {
                    size_bytes: size,
                    files,
                    sha256: hash,
                    potential_savings_bytes: savings,
                });
            }
        }
    }

    groups.sort_by(|a, b|
        b.potential_savings_bytes.cmp(&a.potential_savings_bytes)
    );

    let potential_savings_bytes = groups.iter()
        .map(|group| group.potential_savings_bytes)
        .sum();

    Ok(DuplicateReport {
        groups,
        files_examined: examined,
        files_hashed,
        bytes_hashed,
        potential_savings_bytes,
        complete,
    })
}

#[tauri::command]
pub async fn find_duplicate_files(
    drive: String,
    relative_path: String,
) -> Result<DuplicateReport, String> {
    tauri::async_runtime::spawn_blocking(move || scan(drive, relative_path))
        .await
        .map_err(|e| e.to_string())?
}
