//! Bounded runner for allowlisted, read-only macOS utilities.
//!
//! Callers choose a [`NativeCommand`] variant; they cannot supply a program
//! path or arguments. Every run:
//! - executes a fixed absolute path directly (no shell, no `PATH` lookup),
//! - verifies the executable lives in an SIP-protected system directory, is a
//!   regular file (not a symlink) and is not group/world writable,
//! - starts with a cleared environment (`PATH` fixed, `LC_ALL=C`), `stdin`
//!   closed and `/` as the working directory,
//! - is killed and reaped when it exceeds its deadline,
//! - is killed when standard output exceeds its byte cap,
//! - returns strict UTF-8 standard output or a typed [`CommandError`].
//!
//! This module only *runs* the program. Parsing stays with each collector.

// Collectors migrate to this runner in a follow-up; until then only tests use it.
#![cfg_attr(not(test), allow(dead_code))]

use std::fmt;
use std::io::{self, Read};
use std::os::unix::fs::PermissionsExt;
use std::path::{Component, Path};
use std::process::{Child, Command, Stdio};
use std::sync::Arc;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::mpsc::{self, Receiver};
use std::thread;
use std::time::{Duration, Instant};

/// Directories protected by System Integrity Protection on macOS.
const TRUSTED_DIRS: [&str; 4] = ["/bin", "/sbin", "/usr/bin", "/usr/sbin"];

pub const MIN_TIMEOUT: Duration = Duration::from_millis(10);
pub const MAX_TIMEOUT: Duration = Duration::from_secs(30);
pub const MAX_STDOUT_LIMIT: usize = 8 * 1024 * 1024;
const DEFAULT_TIMEOUT: Duration = Duration::from_secs(2);
const DEFAULT_MAX_STDOUT: usize = 256 * 1024;
const MAX_STDERR: usize = 16 * 1024;
const STDERR_EXCERPT_CHARS: usize = 512;
const MAX_ARGS: usize = 16;
const MAX_ARG_BYTES: usize = 256;
const POLL_INTERVAL: Duration = Duration::from_millis(5);
/// How long to wait for pipes to close after the child exits.
const PIPE_GRACE: Duration = Duration::from_millis(250);

/// `sysctl` keys that may be read with `sysctl -n`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SysctlKey {
    CpuBrand,
    PerformanceCores,
    EfficiencyCores,
}

impl SysctlKey {
    fn name(self) -> &'static str {
        match self {
            SysctlKey::CpuBrand => "machdep.cpu.brand_string",
            SysctlKey::PerformanceCores => "hw.perflevel0.physicalcpu",
            SysctlKey::EfficiencyCores => "hw.perflevel1.physicalcpu",
        }
    }
}

/// The complete allowlist. Each variant maps to one fixed, read-only invocation
/// identical to what the current collectors run.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum NativeCommand {
    /// `/sbin/route -n get default` (telemetry.rs, network_inventory.rs)
    DefaultRoute,
    /// `/usr/bin/pmset -g batt` (battery.rs)
    BatteryStatus,
    /// `/sbin/ifconfig -a` (network_inventory.rs)
    InterfaceList,
    /// `/usr/sbin/sysctl -n <key>` (hardware.rs)
    SysctlValue(SysctlKey),
    /// `/usr/sbin/sysctl vm.swapusage` (memory_diagnostics.rs)
    SwapUsage,
    /// `/usr/bin/vm_stat` (memory_diagnostics.rs)
    VmStat,
    /// `/usr/bin/memory_pressure` (memory_diagnostics.rs)
    MemoryPressure,
    /// `/usr/sbin/ioreg -r -c AppleSmartBattery -d 1` (hardware.rs)
    SmartBattery,
}

impl NativeCommand {
    pub const ALL: [NativeCommand; 10] = [
        NativeCommand::DefaultRoute,
        NativeCommand::BatteryStatus,
        NativeCommand::InterfaceList,
        NativeCommand::SysctlValue(SysctlKey::CpuBrand),
        NativeCommand::SysctlValue(SysctlKey::PerformanceCores),
        NativeCommand::SysctlValue(SysctlKey::EfficiencyCores),
        NativeCommand::SwapUsage,
        NativeCommand::VmStat,
        NativeCommand::MemoryPressure,
        NativeCommand::SmartBattery,
    ];

    fn spec(self) -> Spec {
        let (program, args): (&'static str, Vec<&'static str>) = match self {
            NativeCommand::DefaultRoute => ("/sbin/route", vec!["-n", "get", "default"]),
            NativeCommand::BatteryStatus => ("/usr/bin/pmset", vec!["-g", "batt"]),
            NativeCommand::InterfaceList => ("/sbin/ifconfig", vec!["-a"]),
            NativeCommand::SysctlValue(key) => ("/usr/sbin/sysctl", vec!["-n", key.name()]),
            NativeCommand::SwapUsage => ("/usr/sbin/sysctl", vec!["vm.swapusage"]),
            NativeCommand::VmStat => ("/usr/bin/vm_stat", vec![]),
            NativeCommand::MemoryPressure => ("/usr/bin/memory_pressure", vec![]),
            NativeCommand::SmartBattery => (
                "/usr/sbin/ioreg",
                vec!["-r", "-c", "AppleSmartBattery", "-d", "1"],
            ),
        };
        Spec { program, args }
    }

    /// Default limits. Every allowlisted command measured under 20 ms and
    /// 15 KB of output on an M2 MacBook Air; these leave wide headroom.
    pub fn default_limits(self) -> Limits {
        let timeout = match self {
            NativeCommand::SmartBattery => Duration::from_secs(3),
            _ => DEFAULT_TIMEOUT,
        };
        Limits {
            timeout,
            max_stdout: DEFAULT_MAX_STDOUT,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Limits {
    pub timeout: Duration,
    pub max_stdout: usize,
}

impl Limits {
    fn validate(self) -> Result<(), CommandError> {
        if !(MIN_TIMEOUT..=MAX_TIMEOUT).contains(&self.timeout) {
            return Err(CommandError::InvalidLimits(format!(
                "timeout must be between {MIN_TIMEOUT:?} and {MAX_TIMEOUT:?}"
            )));
        }
        if !(1..=MAX_STDOUT_LIMIT).contains(&self.max_stdout) {
            return Err(CommandError::InvalidLimits(format!(
                "output limit must be between 1 and {MAX_STDOUT_LIMIT} bytes"
            )));
        }
        Ok(())
    }
}

#[derive(Debug)]
pub enum CommandError {
    InvalidLimits(String),
    InvalidArgument(String),
    ExecutableRejected {
        program: String,
        reason: String,
    },
    Spawn {
        program: String,
        source: io::Error,
    },
    TimedOut {
        program: String,
        after: Duration,
    },
    OutputTooLarge {
        program: String,
        limit: usize,
    },
    Failed {
        program: String,
        code: Option<i32>,
        stderr: String,
    },
    NonUtf8Output {
        program: String,
    },
    Io {
        program: String,
        detail: String,
    },
}

impl fmt::Display for CommandError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            CommandError::InvalidLimits(reason) => write!(f, "Invalid command limits: {reason}"),
            CommandError::InvalidArgument(reason) => {
                write!(f, "Invalid command argument: {reason}")
            }
            CommandError::ExecutableRejected { program, reason } => {
                write!(f, "{program} rejected: {reason}")
            }
            CommandError::Spawn { program, source } => {
                write!(f, "Unable to start {program}: {source}")
            }
            CommandError::TimedOut { program, after } => {
                write!(
                    f,
                    "{program} timed out after {} ms and was stopped",
                    after.as_millis()
                )
            }
            CommandError::OutputTooLarge { program, limit } => {
                write!(f, "{program} output exceeded {limit} bytes and was stopped")
            }
            CommandError::Failed {
                program,
                code,
                stderr,
            } => {
                let code = code.map_or_else(|| "a signal".to_string(), |c| format!("status {c}"));
                if stderr.is_empty() {
                    write!(f, "{program} exited with {code}")
                } else {
                    write!(f, "{program} exited with {code}: {stderr}")
                }
            }
            CommandError::NonUtf8Output { program } => {
                write!(f, "{program} produced non-UTF-8 output")
            }
            CommandError::Io { program, detail } => write!(f, "{program} I/O error: {detail}"),
        }
    }
}

impl std::error::Error for CommandError {}

impl From<CommandError> for String {
    fn from(error: CommandError) -> Self {
        error.to_string()
    }
}

/// Runs an allowlisted command with its default limits.
pub fn run(command: NativeCommand) -> Result<String, CommandError> {
    run_with_limits(command, command.default_limits())
}

/// Runs an allowlisted command with caller-chosen, validated limits.
pub fn run_with_limits(command: NativeCommand, limits: Limits) -> Result<String, CommandError> {
    execute(&command.spec(), limits)
}

/// A resolved invocation. Constructed only from [`NativeCommand`] in
/// production code; tests build specs directly to exercise failure paths.
struct Spec {
    program: &'static str,
    args: Vec<&'static str>,
}

fn validate_program(program: &str) -> Result<(), CommandError> {
    let reject = |reason: &str| CommandError::ExecutableRejected {
        program: program.to_string(),
        reason: reason.to_string(),
    };
    let path = Path::new(program);
    if !path.is_absolute()
        || program.contains("//")
        || program.ends_with('/')
        || path
            .components()
            .any(|c| !matches!(c, Component::RootDir | Component::Normal(_)))
    {
        return Err(reject("path must be absolute and normalized"));
    }
    let parent = path.parent().and_then(Path::to_str).unwrap_or("");
    if !TRUSTED_DIRS.contains(&parent) {
        return Err(reject("not in a protected system directory"));
    }
    let metadata = std::fs::symlink_metadata(path).map_err(|_| reject("executable not found"))?;
    if !metadata.file_type().is_file() {
        return Err(reject("not a regular file"));
    }
    let mode = metadata.permissions().mode();
    if mode & 0o111 == 0 {
        return Err(reject("not executable"));
    }
    if mode & 0o022 != 0 {
        return Err(reject("writable by group or others"));
    }
    Ok(())
}

fn validate_args(args: &[&str]) -> Result<(), CommandError> {
    if args.len() > MAX_ARGS {
        return Err(CommandError::InvalidArgument(format!(
            "more than {MAX_ARGS} arguments"
        )));
    }
    for arg in args {
        if arg.len() > MAX_ARG_BYTES {
            return Err(CommandError::InvalidArgument(format!(
                "argument longer than {MAX_ARG_BYTES} bytes"
            )));
        }
        if arg.chars().any(char::is_control) {
            return Err(CommandError::InvalidArgument(
                "argument contains control characters".into(),
            ));
        }
    }
    Ok(())
}

/// Reads up to `cap` bytes. Returns the bytes and whether the cap was exceeded.
/// With `drain_excess`, keeps reading (and discarding) so the child never
/// blocks on a full pipe; otherwise stops at the cap.
fn read_capped(
    mut source: impl Read,
    cap: usize,
    drain_excess: bool,
) -> io::Result<(Vec<u8>, bool)> {
    let mut buffer = Vec::new();
    let mut chunk = [0u8; 8192];
    let mut exceeded = false;
    loop {
        let count = match source.read(&mut chunk) {
            Ok(0) => break,
            Ok(count) => count,
            Err(e) if e.kind() == io::ErrorKind::Interrupted => continue,
            Err(e) => return Err(e),
        };
        if exceeded {
            continue;
        }
        let room = cap - buffer.len();
        if count > room {
            buffer.extend_from_slice(&chunk[..room]);
            exceeded = true;
            if !drain_excess {
                break;
            }
        } else {
            buffer.extend_from_slice(&chunk[..count]);
        }
    }
    Ok((buffer, exceeded))
}

type ReadResult = io::Result<(Vec<u8>, bool)>;

fn spawn_reader(
    source: impl Read + Send + 'static,
    cap: usize,
    drain_excess: bool,
    overflow: Option<Arc<AtomicBool>>,
) -> Receiver<ReadResult> {
    let (sender, receiver) = mpsc::channel();
    thread::spawn(move || {
        let result = read_capped(source, cap, drain_excess);
        if let (Ok((_, true)), Some(flag)) = (&result, &overflow) {
            flag.store(true, Ordering::SeqCst);
        }
        let _ = sender.send(result);
    });
    receiver
}

fn terminate(child: &mut Child) {
    let _ = child.kill();
    let _ = child.wait();
}

fn collect(
    receiver: &Receiver<ReadResult>,
    program: &str,
) -> Result<(Vec<u8>, bool), CommandError> {
    let io_error = |detail: String| CommandError::Io {
        program: program.to_string(),
        detail,
    };
    receiver
        .recv_timeout(PIPE_GRACE)
        .map_err(|_| io_error("output pipe did not close after exit".into()))?
        .map_err(|e| io_error(e.to_string()))
}

fn execute(spec: &Spec, limits: Limits) -> Result<String, CommandError> {
    limits.validate()?;
    validate_program(spec.program)?;
    validate_args(&spec.args)?;
    let program = spec.program.to_string();

    let mut child = Command::new(spec.program)
        .args(&spec.args)
        .env_clear()
        .env("PATH", "/usr/bin:/bin:/usr/sbin:/sbin")
        .env("LC_ALL", "C")
        .current_dir("/")
        .stdin(Stdio::null())
        .stdout(Stdio::piped())
        .stderr(Stdio::piped())
        .spawn()
        .map_err(|source| CommandError::Spawn {
            program: program.clone(),
            source,
        })?;

    let overflow = Arc::new(AtomicBool::new(false));
    let stdout = child.stdout.take().expect("stdout is piped");
    let stderr = child.stderr.take().expect("stderr is piped");
    let stdout_rx = spawn_reader(
        stdout,
        limits.max_stdout,
        false,
        Some(Arc::clone(&overflow)),
    );
    let stderr_rx = spawn_reader(stderr, MAX_STDERR, true, None);

    let started = Instant::now();
    let deadline = started + limits.timeout;
    let status = loop {
        if overflow.load(Ordering::SeqCst) {
            terminate(&mut child);
            return Err(CommandError::OutputTooLarge {
                program,
                limit: limits.max_stdout,
            });
        }
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) => {}
            Err(e) => {
                terminate(&mut child);
                return Err(CommandError::Io {
                    program,
                    detail: e.to_string(),
                });
            }
        }
        if Instant::now() >= deadline {
            terminate(&mut child);
            return Err(CommandError::TimedOut {
                program,
                after: started.elapsed(),
            });
        }
        thread::sleep(POLL_INTERVAL);
    };

    let (stdout, exceeded) = collect(&stdout_rx, &program)?;
    if exceeded {
        return Err(CommandError::OutputTooLarge {
            program,
            limit: limits.max_stdout,
        });
    }
    if !status.success() {
        let stderr = collect(&stderr_rx, &program)
            .map(|(bytes, _)| {
                String::from_utf8_lossy(&bytes)
                    .trim()
                    .chars()
                    .take(STDERR_EXCERPT_CHARS)
                    .collect()
            })
            .unwrap_or_default();
        return Err(CommandError::Failed {
            program,
            code: status.code(),
            stderr,
        });
    }
    String::from_utf8(stdout).map_err(|_| CommandError::NonUtf8Output { program })
}

#[cfg(test)]
mod tests {
    use super::*;

    fn spec(program: &'static str, args: &[&'static str]) -> Spec {
        Spec {
            program,
            args: args.to_vec(),
        }
    }

    fn limits(timeout_ms: u64, max_stdout: usize) -> Limits {
        Limits {
            timeout: Duration::from_millis(timeout_ms),
            max_stdout,
        }
    }

    #[test]
    fn allowlist_uses_fixed_trusted_programs_and_bounded_limits() {
        for command in NativeCommand::ALL {
            let spec = command.spec();
            validate_program(spec.program).unwrap_or_else(|e| panic!("{command:?}: {e}"));
            validate_args(&spec.args).unwrap_or_else(|e| panic!("{command:?}: {e}"));
            command
                .default_limits()
                .validate()
                .expect("default limits are valid");
        }
    }

    #[test]
    fn allowlisted_commands_succeed_live_with_parser_anchors() {
        // Read-only queries; each anchor is text a current collector parses.
        let anchors: [(NativeCommand, &str); 8] = [
            (NativeCommand::DefaultRoute, "interface:"),
            (NativeCommand::BatteryStatus, "Now drawing from"),
            (NativeCommand::InterfaceList, "lo0:"),
            (NativeCommand::SysctlValue(SysctlKey::CpuBrand), "Apple"),
            (NativeCommand::SwapUsage, "used = "),
            (NativeCommand::VmStat, "page size of"),
            (
                NativeCommand::MemoryPressure,
                "System-wide memory free percentage:",
            ),
            (NativeCommand::SmartBattery, "\"CycleCount\" = "),
        ];
        for (command, anchor) in anchors {
            let started = Instant::now();
            let output = run(command).unwrap_or_else(|e| panic!("{command:?}: {e}"));
            assert!(!output.trim().is_empty(), "{command:?} produced no output");
            assert!(output.contains(anchor), "{command:?} missing {anchor:?}");
            println!(
                "LIVE {command:?}: {} bytes in {:?}",
                output.len(),
                started.elapsed()
            );
        }
        for key in [SysctlKey::PerformanceCores, SysctlKey::EfficiencyCores] {
            let value = run(NativeCommand::SysctlValue(key)).unwrap();
            let cores: u32 = value
                .trim()
                .parse()
                .unwrap_or_else(|_| panic!("{key:?}: {value:?}"));
            assert!(cores > 0, "{key:?} reported zero cores");
        }
    }

    #[test]
    fn returns_stdout_on_success() {
        let output = execute(&spec("/bin/echo", &["aegis"]), limits(1000, 64)).unwrap();
        assert_eq!(output, "aegis\n");
    }

    #[test]
    fn environment_is_cleared_and_fixed() {
        // SAFETY: test-only; no other test reads this variable.
        unsafe { std::env::set_var("AEGIS_RUNNER_LEAK_CHECK", "leaked") };
        let output = execute(&spec("/usr/bin/env", &[]), limits(1000, 4096)).unwrap();
        let mut lines: Vec<&str> = output.lines().collect();
        lines.sort_unstable();
        assert_eq!(lines, ["LC_ALL=C", "PATH=/usr/bin:/bin:/usr/sbin:/sbin"]);
    }

    #[test]
    fn arguments_are_not_shell_interpreted() {
        let output = execute(
            &spec("/bin/echo", &["$(id); `id` | true"]),
            limits(1000, 64),
        )
        .unwrap();
        assert_eq!(output, "$(id); `id` | true\n");
    }

    #[test]
    fn kills_and_reaps_on_timeout() {
        let started = Instant::now();
        let error = execute(&spec("/bin/sleep", &["5"]), limits(150, 64)).unwrap_err();
        assert!(matches!(error, CommandError::TimedOut { .. }), "{error}");
        assert!(
            started.elapsed() < Duration::from_secs(2),
            "timeout was not enforced"
        );
    }

    #[test]
    fn stops_runaway_output_at_cap() {
        let started = Instant::now();
        let error = execute(&spec("/usr/bin/yes", &[]), limits(5000, 1024)).unwrap_err();
        assert!(
            matches!(error, CommandError::OutputTooLarge { limit: 1024, .. }),
            "{error}"
        );
        assert!(
            started.elapsed() < Duration::from_secs(2),
            "cap was not enforced promptly"
        );
    }

    #[test]
    fn output_exactly_at_cap_is_accepted() {
        let output = execute(&spec("/bin/echo", &["abc"]), limits(1000, 4)).unwrap();
        assert_eq!(output, "abc\n");
        assert!(matches!(
            execute(&spec("/bin/echo", &["abcd"]), limits(1000, 4)),
            Err(CommandError::OutputTooLarge { .. })
        ));
    }

    #[test]
    fn reports_nonzero_exit_with_stderr_excerpt() {
        let error = execute(&spec("/usr/bin/false", &[]), limits(1000, 64)).unwrap_err();
        assert!(
            matches!(error, CommandError::Failed { code: Some(1), .. }),
            "{error}"
        );

        let error =
            execute(&spec("/bin/ls", &["/aegis-missing-path"]), limits(1000, 64)).unwrap_err();
        match error {
            CommandError::Failed { stderr, .. } => assert!(stderr.contains("aegis-missing-path")),
            other => panic!("unexpected {other}"),
        }
    }

    #[test]
    fn rejects_non_utf8_output() {
        let error = execute(&spec("/usr/bin/printf", &["\\377"]), limits(1000, 64)).unwrap_err();
        assert!(
            matches!(error, CommandError::NonUtf8Output { .. }),
            "{error}"
        );
    }

    #[test]
    fn rejects_untrusted_executables() {
        let cases = [
            "sleep",
            "./sleep",
            "/bin/../bin/sleep",
            "/bin//sleep/",
            "/opt/homebrew/bin/node",
            "/usr/local/bin/ollama",
            "/tmp/sleep",
            "/bin/aegis-does-not-exist",
            "/bin",
        ];
        for program in cases {
            let error = validate_program(program).unwrap_err();
            assert!(
                matches!(error, CommandError::ExecutableRejected { .. }),
                "{program}: {error}"
            );
        }
    }

    #[test]
    fn rejects_invalid_arguments() {
        let long: &'static str = Box::leak("x".repeat(MAX_ARG_BYTES + 1).into_boxed_str());
        let many = vec!["a"; MAX_ARGS + 1];
        for args in [vec!["a\0b"], vec!["line\nbreak"], vec![long], many] {
            let error = execute(
                &Spec {
                    program: "/bin/echo",
                    args,
                },
                limits(1000, 64),
            )
            .unwrap_err();
            assert!(matches!(error, CommandError::InvalidArgument(_)), "{error}");
        }
    }

    #[test]
    fn rejects_out_of_range_limits() {
        for bad in [
            limits(0, 64),
            limits(5, 64),
            limits(30_001, 64),
            limits(1000, 0),
            limits(1000, MAX_STDOUT_LIMIT + 1),
        ] {
            let error = execute(&spec("/bin/echo", &[]), bad).unwrap_err();
            assert!(matches!(error, CommandError::InvalidLimits(_)), "{error}");
        }
    }

    #[test]
    fn errors_convert_to_user_facing_strings() {
        let message: String = execute(&spec("/bin/sleep", &["5"]), limits(50, 64))
            .unwrap_err()
            .into();
        assert!(
            message.starts_with("/bin/sleep timed out after"),
            "{message}"
        );
    }
}
