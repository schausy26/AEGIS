//! Experimental, one-shot, UID-authenticated battery diagnostic only.
//! Not a messaging gateway or authorization for desktop control.
use std::fs::{self, Permissions};
use std::io::{self, Read, Write};
use std::os::fd::AsRawFd;
use std::os::unix::fs::{MetadataExt, PermissionsExt};
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

unsafe extern "C" {
    fn getpeereid(fd: i32, euid: *mut u32, egid: *mut u32) -> i32;
    fn geteuid() -> u32;
}

const REQUEST: &[u8] = b"BATTERY/1\n";
const MAX_RESPONSE: usize = 128;

fn peer_uid(stream: &UnixStream) -> io::Result<u32> {
    let (mut uid, mut gid) = (0, 0);
    if unsafe { getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) } != 0 {
        return Err(io::Error::last_os_error());
    }
    Ok(uid)
}

fn authenticate(stream: &UnixStream, expected_uid: u32) -> io::Result<()> {
    if expected_uid == 0 || peer_uid(stream)? != expected_uid {
        return Err(io::Error::new(io::ErrorKind::PermissionDenied, "peer UID rejected"));
    }
    Ok(())
}

fn response() -> io::Result<Vec<u8>> {
    let output = Command::new("/usr/bin/pmset").args(["-g", "batt"]).env_clear().output()?;
    if !output.status.success() || output.stdout.len() > 8192 {
        return Err(io::Error::other("battery query failed"));
    }
    let text = std::str::from_utf8(&output.stdout).map_err(|_| io::Error::other("invalid battery output"))?;
    let percentage = text.lines().find(|line| line.contains("InternalBattery") && line.contains('%'))
        .and_then(|line| line.split('%').next())
        .and_then(|prefix| prefix.split_whitespace().last())
        .and_then(|value| value.parse::<u8>().ok())
        .filter(|value| *value <= 100)
        .ok_or_else(|| io::Error::other("battery percentage unavailable"))?;
    Ok(format!("BATTERY/1 {percentage}\n").into_bytes())
}

fn serve_stream(mut stream: UnixStream, expected_uid: u32, battery: impl FnOnce() -> io::Result<Vec<u8>>) -> io::Result<()> {
    authenticate(&stream, expected_uid)?;
    stream.set_read_timeout(Some(Duration::from_secs(2)))?;
    stream.set_write_timeout(Some(Duration::from_secs(2)))?;
    let mut request = Vec::new();
    (&mut stream).take((REQUEST.len() + 1) as u64).read_to_end(&mut request)?;
    if request != REQUEST { return Err(io::Error::new(io::ErrorKind::InvalidData, "request rejected")); }
    let result = battery()?;
    if result.len() > MAX_RESPONSE { return Err(io::Error::other("response too large")); }
    stream.write_all(&result)
}

fn validate_directory(path: &Path) -> io::Result<()> {
    let meta = fs::symlink_metadata(path)?;
    let uid = unsafe { geteuid() };
    if uid == 0 || !meta.is_dir() || meta.file_type().is_symlink() || meta.uid() != uid || meta.mode() & 0o022 != 0 {
        return Err(io::Error::new(io::ErrorKind::PermissionDenied, "unsafe socket directory"));
    }
    Ok(())
}

fn run_server(path: &Path, peer: u32) -> io::Result<()> {
    if peer == 0 || peer == unsafe { geteuid() } { return Err(io::Error::other("use a distinct non-root peer UID")); }
    validate_directory(path.parent().ok_or_else(|| io::Error::other("missing socket directory"))?)?;
    let listener = UnixListener::bind(path)?; // Never removes or replaces an existing path.
    fs::set_permissions(path, Permissions::from_mode(0o666))?;
    listener.set_nonblocking(true)?;
    eprintln!("one-shot battery listener ready");
    let deadline = Instant::now() + Duration::from_secs(180);
    loop {
        match listener.accept() {
            Ok((stream, _)) => return serve_stream(stream, peer, response),
            Err(error) if error.kind() == io::ErrorKind::WouldBlock && Instant::now() < deadline => std::thread::sleep(Duration::from_millis(50)),
            Err(error) if error.kind() == io::ErrorKind::WouldBlock => return Err(io::Error::new(io::ErrorKind::TimedOut, "listener timed out")),
            Err(error) => return Err(error),
        }
    }
}

fn run_client(path: &Path, peer: u32) -> io::Result<()> {
    if peer == 0 || peer == unsafe { geteuid() } { return Err(io::Error::other("use a distinct non-root peer UID")); }
    let mut stream = UnixStream::connect(path)?;
    authenticate(&stream, peer)?;
    stream.set_read_timeout(Some(Duration::from_secs(2)))?;
    stream.set_write_timeout(Some(Duration::from_secs(2)))?;
    stream.write_all(REQUEST)?;
    stream.shutdown(std::net::Shutdown::Write)?;
    let mut output = Vec::new();
    stream.take((MAX_RESPONSE + 1) as u64).read_to_end(&mut output)?;
    let text = std::str::from_utf8(&output).map_err(|_| io::Error::other("invalid response"))?;
    let value = text.strip_prefix("BATTERY/1 ").and_then(|v| v.strip_suffix('\n')).and_then(|v| v.parse::<u8>().ok()).filter(|v| *v <= 100).ok_or_else(|| io::Error::other("invalid response"))?;
    println!("Battery: {value}%");
    Ok(())
}

fn main() -> io::Result<()> {
    let args: Vec<_> = std::env::args().collect();
    if args.len() != 4 { return Err(io::Error::other("usage: battery-ipc server|client SOCKET EXPECTED_PEER_UID")); }
    let uid = args[3].parse().map_err(|_| io::Error::other("invalid UID"))?;
    match args[1].as_str() {
        "server" => run_server(Path::new(&args[2]), uid),
        "client" => run_client(Path::new(&args[2]), uid),
        _ => Err(io::Error::other("unsupported operation")),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::{Arc, atomic::{AtomicBool, Ordering}};
    use std::thread;

    #[test]
    fn correct_peer_can_request_battery() {
        let (server, mut client) = UnixStream::pair().unwrap();
        let uid = unsafe { geteuid() };
        let task = thread::spawn(move || serve_stream(server, uid, || Ok(b"BATTERY/1 47\n".to_vec())));
        authenticate(&client, uid).unwrap();
        client.write_all(REQUEST).unwrap();
        client.shutdown(std::net::Shutdown::Write).unwrap();
        let mut result = String::new(); client.read_to_string(&mut result).unwrap();
        assert_eq!(result, "BATTERY/1 47\n"); task.join().unwrap().unwrap();
    }

    #[test]
    fn wrong_uid_is_rejected_before_request_or_measurement() {
        let (server, _client) = UnixStream::pair().unwrap();
        let called = Arc::new(AtomicBool::new(false));
        let marker = called.clone();
        assert_eq!(serve_stream(server, unsafe { geteuid() } + 1, || { marker.store(true, Ordering::SeqCst); Ok(vec![]) }).unwrap_err().kind(), io::ErrorKind::PermissionDenied);
        assert!(!called.load(Ordering::SeqCst));
    }

    #[test]
    fn malformed_request_never_calls_battery() {
        let (server, mut client) = UnixStream::pair().unwrap();
        let uid = unsafe { geteuid() };
        let task = thread::spawn(move || serve_stream(server, uid, || panic!("unexpected measurement")));
        client.write_all(b"RUN SHELL\n").unwrap();
        client.shutdown(std::net::Shutdown::Write).unwrap();
        assert_eq!(task.join().unwrap().unwrap_err().kind(), io::ErrorKind::InvalidData);
    }

    #[test]
    fn client_authentication_rejects_wrong_uid() {
        let (server, _client) = UnixStream::pair().unwrap();
        assert!(authenticate(&server, unsafe { geteuid() } + 1).is_err());
        assert!(authenticate(&server, 0).is_err());
    }

    #[test]
    fn valid_prefix_with_extra_data_is_rejected() {
        let (server, mut client) = UnixStream::pair().unwrap();
        let uid = unsafe { geteuid() };
        let task = thread::spawn(move || serve_stream(server, uid, || panic!("unexpected measurement")));
        client.write_all(b"BATTERY/1\nX").unwrap();
        client.shutdown(std::net::Shutdown::Write).unwrap();
        assert_eq!(task.join().unwrap().unwrap_err().kind(), io::ErrorKind::InvalidData);
    }

    #[test]
    fn actual_battery_reading_has_bounded_numeric_format() {
        let measured = response().unwrap();
        let text = std::str::from_utf8(&measured).unwrap();
        let value: u8 = text.strip_prefix("BATTERY/1 ").unwrap().strip_suffix('\n').unwrap().parse().unwrap();
        assert!(value <= 100);
    }
}
