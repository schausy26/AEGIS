// Phase 5.3 read-only Command Center client for the permanent AEGIS
// Conversation Service. It uses one authenticated local Unix socket per
// request, validates the peer UID and exact CDHash, parses only versioned
// read-only responses, and returns explicit disconnected states. It never
// sends a mutation, starts the service, or exposes arbitrary socket paths to
// the frontend.

use serde::{Deserialize, Serialize};
use std::ffi::{CString, c_char, c_void};
use std::fs;
use std::io::{Read, Write};
use std::net::Shutdown;
use std::os::unix::fs::{FileTypeExt, MetadataExt};
use std::os::unix::io::AsRawFd;
use std::os::unix::net::UnixStream;
use std::path::Path;
use std::time::{Duration, SystemTime, UNIX_EPOCH};

pub const PROTOCOL_VERSION: u32 = 1;
pub const SERVICE_SOCKET: &str = "/private/tmp/com.aegis.conversation.502/management.sock";
pub const SERVICE_LABEL: &str = "com.aegis.conversation.service";
pub const SERVICE_IDENTIFIER: &str = "com.aegis.conversation.service";
pub const COMMAND_CENTER_UID: u32 = 501;
pub const SERVICE_UID: u32 = 502;

// The UI must distinguish a local failure to verify the service process from a
// service-side decision to deny this client.
const SIDE_SERVICE_AUTHENTICATION: &str = "service_authentication";
const SIDE_CLIENT_AUTHORIZATION: &str = "client_authorization";

const REQUEST_TIMEOUT: Duration = Duration::from_millis(1_500);
const MAX_REQUEST_BYTES: usize = 256;
const MAX_RESPONSE_BYTES: usize = 2_048;
const HEALTH_STALE_AFTER_MS: i64 = 30_000;
const FUTURE_SKEW_MS: i64 = 5_000;

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct CapabilityView {
    pub id: String,
    pub name: String,
    pub state: String,
    pub read_only: bool,
    pub implemented: bool,
    pub authorization: String,
}

#[derive(Debug, Clone, Serialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct ConversationServiceStatus {
    /// connected, stale, offline, unavailable, unauthorized,
    /// incompatible_protocol, timeout, disconnected, malformed_response
    pub connection: String,
    pub reason: Option<String>,
    pub protocol_version: Option<u32>,
    pub polled_at_ms: i64,
    pub heartbeat_age_ms: Option<i64>,
    pub heartbeat_fresh: Option<bool>,
    pub service_updated_at: Option<String>,
    pub label: Option<String>,
    pub identifier: Option<String>,
    pub state: Option<String>,
    pub service_reason: Option<String>,
    pub launch_attempt: Option<u32>,
    pub listener_lock: Option<String>,
    pub refresh_status: Option<String>,
    pub refresh_last_success_at: Option<String>,
    pub refresh_last_observed_at: Option<String>,
    pub refresh_failure_count: Option<u32>,
    pub capabilities: Vec<CapabilityView>,
    pub operational: bool,
    /// Set only for unauthorized failures: service_authentication means this
    /// Command Center could not verify the service peer; client_authorization
    /// means the service rejected this client.
    pub failure_side: Option<String>,
    /// Bounded verification stage for local service authentication failures.
    pub verification_stage: Option<String>,
    /// Security.framework OSStatus for the failing verification stage.
    pub os_status: Option<i32>,
}

impl ConversationServiceStatus {
    fn failure(connection: &str, reason: &str, polled_at_ms: i64) -> Self {
        Self {
            connection: connection.to_owned(),
            reason: Some(reason.to_owned()),
            protocol_version: None,
            polled_at_ms,
            heartbeat_age_ms: None,
            heartbeat_fresh: None,
            service_updated_at: None,
            label: None,
            identifier: None,
            state: None,
            service_reason: None,
            launch_attempt: None,
            listener_lock: None,
            refresh_status: None,
            refresh_last_success_at: None,
            refresh_last_observed_at: None,
            refresh_failure_count: None,
            capabilities: Vec::new(),
            operational: false,
            failure_side: None,
            verification_stage: None,
            os_status: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct UnauthorizedFailure {
    reason: &'static str,
    side: &'static str,
    stage: Option<&'static str>,
    os_status: Option<i32>,
}

impl UnauthorizedFailure {
    fn service(reason: &'static str, stage: &'static str, os_status: Option<i32>) -> Self {
        Self {
            reason,
            side: SIDE_SERVICE_AUTHENTICATION,
            stage: Some(stage),
            os_status,
        }
    }

    fn denied(reason: &'static str, stage: &'static str) -> Self {
        Self {
            reason,
            side: SIDE_CLIENT_AUTHORIZATION,
            stage: Some(stage),
            os_status: None,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
enum Failure {
    Offline(&'static str),
    Unavailable(&'static str),
    Unauthorized(UnauthorizedFailure),
    Incompatible(u32),
    Timeout,
    Disconnected,
    Malformed(&'static str),
}

impl Failure {
    fn connection(&self) -> &'static str {
        match self {
            Self::Offline(_) => "offline",
            Self::Unavailable(_) => "unavailable",
            Self::Unauthorized(_) => "unauthorized",
            Self::Incompatible(_) => "incompatible_protocol",
            Self::Timeout => "timeout",
            Self::Disconnected => "disconnected",
            Self::Malformed(_) => "malformed_response",
        }
    }

    fn reason(&self) -> String {
        match self {
            Self::Offline(reason) | Self::Unavailable(reason) | Self::Malformed(reason) => {
                (*reason).to_owned()
            }
            Self::Unauthorized(failure) => failure.reason.to_owned(),
            Self::Incompatible(version) => format!("unsupported_version_{version}"),
            Self::Timeout => "response_timeout".to_owned(),
            Self::Disconnected => "unexpected_disconnect".to_owned(),
        }
    }

    fn protocol_version(&self) -> Option<u32> {
        match self {
            Self::Incompatible(version) => Some(*version),
            _ => None,
        }
    }
}

#[derive(Debug, Clone)]
struct ClientConfig {
    socket_path: String,
    local_uid: u32,
    expected_peer_uid: u32,
    expected_peer_pin: Option<String>,
    verify_peer_signature: bool,
    timeout: Duration,
}

impl ClientConfig {
    fn production() -> Self {
        // The service CDHash pin is supplied at build time after the service
        // build is qualified. With no pin, the client fails closed.
        let pin = option_env!("AEGIS_SERVICE_CDHASH_PIN")
            .filter(|value| valid_pin(value))
            .map(str::to_owned);
        Self {
            socket_path: SERVICE_SOCKET.to_owned(),
            local_uid: COMMAND_CENTER_UID,
            expected_peer_uid: SERVICE_UID,
            expected_peer_pin: pin,
            verify_peer_signature: true,
            timeout: REQUEST_TIMEOUT,
        }
    }
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct StatusResponse {
    version: u32,
    result: String,
    command: String,
    label: String,
    identifier: String,
    state: String,
    reason: String,
    updated_at: String,
    launch_attempt: u32,
    listener_lock: String,
    capability_count: u32,
    refresh_status: String,
    refresh_last_success_at: Option<String>,
    refresh_last_observed_at: Option<String>,
    refresh_failure_count: u32,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct CapabilitiesResponse {
    version: u32,
    result: String,
    command: String,
    capabilities: Vec<CapabilityItem>,
}

#[derive(Debug, Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct CapabilityItem {
    id: String,
    name: String,
    state: String,
    read_only: bool,
    implemented: bool,
    authorization: String,
}

fn valid_pin(pin: &str) -> bool {
    pin.len() == 40
        && pin
            .bytes()
            .all(|b| b.is_ascii_digit() || (b'a'..=b'f').contains(&b))
}

fn valid_token(value: &str) -> bool {
    !value.is_empty()
        && value.len() <= 64
        && value
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'.' || b == b'_' || b == b'-')
}

fn now_ms() -> i64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .map(|duration| duration.as_millis() as i64)
        .unwrap_or(0)
}

fn timestamp_ms(value: &str) -> Option<i64> {
    let bytes = value.as_bytes();
    if bytes.len() < 20
        || bytes[4] != b'-'
        || bytes[7] != b'-'
        || bytes[10] != b'T'
        || bytes[13] != b':'
        || bytes[16] != b':'
        || bytes.last() != Some(&b'Z')
    {
        return None;
    }
    let number = |start: usize, len: usize| -> Option<i64> {
        let text = value.get(start..start + len)?;
        if !text.bytes().all(|b| b.is_ascii_digit()) {
            return None;
        }
        text.parse().ok()
    };
    let year = number(0, 4)?;
    let month = number(5, 2)?;
    let day = number(8, 2)?;
    let hour = number(11, 2)?;
    let minute = number(14, 2)?;
    let second = number(17, 2)?;
    if !(1970..=9999).contains(&year)
        || !(1..=12).contains(&month)
        || !(1..=31).contains(&day)
        || hour > 23
        || minute > 59
        || second > 60
    {
        return None;
    }
    let mut fraction_ms = 0i64;
    if bytes.len() > 20 {
        if bytes[19] != b'.' {
            return None;
        }
        let fraction = value.get(20..bytes.len() - 1)?;
        if fraction.is_empty()
            || fraction.len() > 9
            || !fraction.bytes().all(|b| b.is_ascii_digit())
        {
            return None;
        }
        let mut padded = fraction.to_owned();
        while padded.len() < 3 {
            padded.push('0');
        }
        fraction_ms = padded[..3].parse().ok()?;
    }
    // Days from civil date (Howard Hinnant's algorithm), UTC only.
    let y = year - if month <= 2 { 1 } else { 0 };
    let era = if y >= 0 { y } else { y - 399 } / 400;
    let yoe = y - era * 400;
    let mp = month + if month > 2 { -3 } else { 9 };
    let doy = (153 * mp + 2) / 5 + day - 1;
    let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy;
    let days = era * 146_097 + doe - 719_468;
    Some(days * 86_400_000 + hour * 3_600_000 + minute * 60_000 + second * 1_000 + fraction_ms)
}

fn effective_uid() -> u32 {
    // SAFETY: geteuid has no pointer arguments and no failure mode.
    unsafe { geteuid() }
}

fn check_local_account(config: &ClientConfig) -> Result<(), Failure> {
    if effective_uid() != config.local_uid {
        return Err(Failure::Unauthorized(UnauthorizedFailure::service(
            "wrong_local_account",
            "local_account",
            None,
        )));
    }

    Ok(())
}

fn validate_socket_boundary(config: &ClientConfig) -> Result<(), Failure> {
    let path = Path::new(&config.socket_path);
    let metadata = match fs::symlink_metadata(path) {
        Ok(metadata) => metadata,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            return Err(Failure::Offline("service_not_running"));
        }
        Err(_) => return Err(Failure::Unavailable("socket_unavailable")),
    };
    if !metadata.file_type().is_socket() {
        return Err(Failure::Unavailable("socket_path_unsafe"));
    }
    if metadata.uid() != config.expected_peer_uid {
        return Err(Failure::Unauthorized(UnauthorizedFailure::service(
            "socket_owner_mismatch",
            "socket_boundary",
            None,
        )));
    }
    if metadata.mode() & 0o022 != 0 || metadata.mode() & 0o7777 != 0o600 {
        return Err(Failure::Unavailable("socket_permissions"));
    }
    let Some(parent) = path.parent() else {
        return Err(Failure::Unavailable("socket_directory_unsafe"));
    };
    let parent_metadata = match fs::symlink_metadata(parent) {
        Ok(metadata) => metadata,
        Err(_) => return Err(Failure::Unavailable("socket_directory_unsafe")),
    };
    if !parent_metadata.file_type().is_dir()
        || parent_metadata.uid() != config.expected_peer_uid
        || parent_metadata.mode() & 0o7777 != 0o700
    {
        return Err(Failure::Unavailable("socket_directory_unsafe"));
    }
    Ok(())
}

fn authenticate_peer(stream: &UnixStream, config: &ClientConfig) -> Result<(), Failure> {
    #[cfg(target_os = "macos")]
    {
        let mut uid: u32 = 0;
        let mut gid: u32 = 0;
        // SAFETY: getpeereid writes two u32 values to valid stack pointers.
        let status = unsafe { getpeereid(stream.as_raw_fd(), &mut uid, &mut gid) };
        if status != 0 || uid != config.expected_peer_uid {
            return Err(Failure::Unauthorized(UnauthorizedFailure::service(
                "wrong_peer_account",
                "peer_uid",
                None,
            )));
        }
        if !config.verify_peer_signature {
            return Ok(());
        }
        let Some(pin) = config.expected_peer_pin.as_deref() else {
            return Err(Failure::Unauthorized(UnauthorizedFailure::service(
                "service_pin_unconfigured",
                "service_pin",
                None,
            )));
        };
        if !valid_pin(pin) {
            return Err(Failure::Unauthorized(UnauthorizedFailure::service(
                "service_pin_invalid",
                "service_pin",
                None,
            )));
        }
        if let Err(verification) = verify_peer_cdhash(stream.as_raw_fd(), pin) {
            return Err(Failure::Unauthorized(UnauthorizedFailure::service(
                verification.reason(),
                verification.stage,
                verification.os_status,
            )));
        }
        Ok(())
    }
    #[cfg(not(target_os = "macos"))]
    {
        let _ = (stream, config);
        Err(Failure::Unavailable("unsupported_platform"))
    }
}

fn read_bounded(stream: &mut UnixStream) -> Result<Vec<u8>, Failure> {
    let mut output = Vec::new();
    let mut buffer = [0u8; 512];
    loop {
        match stream.read(&mut buffer) {
            Ok(0) => break,
            Ok(count) => {
                output.extend_from_slice(&buffer[..count]);
                if output.len() > MAX_RESPONSE_BYTES {
                    return Err(Failure::Malformed("response_too_large"));
                }
            }
            Err(error)
                if error.kind() == std::io::ErrorKind::WouldBlock
                    || error.kind() == std::io::ErrorKind::TimedOut =>
            {
                return Err(Failure::Timeout);
            }
            Err(error) if error.kind() == std::io::ErrorKind::ConnectionReset => {
                return Err(Failure::Disconnected);
            }
            Err(error) if error.kind() == std::io::ErrorKind::Interrupted => continue,
            Err(_) => return Err(Failure::Disconnected),
        }
    }
    if output.is_empty() {
        return Err(Failure::Disconnected);
    }
    Ok(output)
}

fn parse_envelope(data: &[u8], expected_command: &str) -> Result<serde_json::Value, Failure> {
    let value: serde_json::Value =
        serde_json::from_slice(data).map_err(|_| Failure::Malformed("invalid_json"))?;
    let object = value
        .as_object()
        .ok_or(Failure::Malformed("response_not_object"))?;
    let result = object
        .get("result")
        .and_then(|value| value.as_str())
        .ok_or(Failure::Malformed("missing_result"))?;
    if result == "denied" {
        let reason = object
            .get("reason")
            .and_then(|value| value.as_str())
            .unwrap_or("denied");
        return Err(match reason {
            "unconfigured" | "unauthorized_peer" | "wrong_account" => {
                Failure::Unauthorized(UnauthorizedFailure::denied(
                    match reason {
                        "unconfigured" => "service_policy_unconfigured",
                        "wrong_account" => "service_wrong_account",
                        _ => "unauthorized_peer",
                    },
                    "service_denial",
                ))
            }
            _ => Failure::Malformed("request_denied"),
        });
    }
    if result != "ok" {
        return Err(Failure::Malformed("invalid_result"));
    }
    let version = object
        .get("version")
        .and_then(|value| value.as_u64())
        .ok_or(Failure::Malformed("missing_version"))?;
    if version != u64::from(PROTOCOL_VERSION) {
        return Err(Failure::Incompatible(
            u32::try_from(version).unwrap_or(u32::MAX),
        ));
    }
    match object.get("command").and_then(|value| value.as_str()) {
        Some(command) if command == expected_command => {}
        _ => return Err(Failure::Malformed("unexpected_command")),
    }
    Ok(value)
}

fn query(config: &ClientConfig, command: &str) -> Result<serde_json::Value, Failure> {
    check_local_account(config)?;
    validate_socket_boundary(config)?;
    let request = format!("{{\"command\":\"{command}\"}}");
    if request.len() > MAX_REQUEST_BYTES {
        return Err(Failure::Malformed("request_too_large"));
    }
    let mut stream = match UnixStream::connect(&config.socket_path) {
        Ok(stream) => stream,
        Err(error) if error.kind() == std::io::ErrorKind::NotFound => {
            return Err(Failure::Offline("service_not_running"));
        }
        Err(error) if error.kind() == std::io::ErrorKind::ConnectionRefused => {
            return Err(Failure::Offline("service_not_running"));
        }
        Err(error) if error.kind() == std::io::ErrorKind::PermissionDenied => {
            return Err(Failure::Unavailable("socket_access_not_approved"));
        }
        Err(_) => return Err(Failure::Unavailable("socket_connect_failed")),
    };
    if stream.set_read_timeout(Some(config.timeout)).is_err()
        || stream.set_write_timeout(Some(config.timeout)).is_err()
    {
        return Err(Failure::Unavailable("socket_timeout_setup_failed"));
    }
    authenticate_peer(&stream, config)?;
    if stream.write_all(request.as_bytes()).is_err() || stream.shutdown(Shutdown::Write).is_err() {
        return Err(Failure::Disconnected);
    }
    let data = read_bounded(&mut stream)?;
    parse_envelope(&data, command)
}

fn parse_status(value: serde_json::Value) -> Result<StatusResponse, Failure> {
    let status: StatusResponse =
        serde_json::from_value(value).map_err(|_| Failure::Malformed("malformed_status"))?;
    if status.version != PROTOCOL_VERSION
        || status.result != "ok"
        || status.command != "status"
        || status.label != SERVICE_LABEL
        || status.identifier != SERVICE_IDENTIFIER
        || !valid_token(&status.state)
        || !valid_token(&status.reason)
        || !valid_token(&status.listener_lock)
        || !valid_token(&status.refresh_status)
        || status.launch_attempt == 0
        || status.capability_count == 0
        || status.capability_count > 16
        || timestamp_ms(&status.updated_at).is_none()
    {
        return Err(Failure::Malformed("malformed_status"));
    }
    match (
        &status.refresh_last_success_at,
        &status.refresh_last_observed_at,
    ) {
        (None, None) => {}
        (Some(last), Some(observed)) => {
            let invalid = || Failure::Malformed("malformed_status");
            let success = timestamp_ms(last).ok_or_else(invalid)?;
            if timestamp_ms(observed).ok_or_else(invalid)? > success
                || success > timestamp_ms(&status.updated_at).ok_or_else(invalid)?
            {
                return Err(invalid());
            }
        }
        _ => return Err(Failure::Malformed("malformed_status")),
    }
    Ok(status)
}

fn parse_capabilities(value: serde_json::Value) -> Result<CapabilitiesResponse, Failure> {
    let capabilities: CapabilitiesResponse =
        serde_json::from_value(value).map_err(|_| Failure::Malformed("malformed_capabilities"))?;
    if capabilities.version != PROTOCOL_VERSION
        || capabilities.result != "ok"
        || capabilities.command != "capabilities"
        || capabilities.capabilities.is_empty()
        || capabilities.capabilities.len() > 16
    {
        return Err(Failure::Malformed("malformed_capabilities"));
    }
    for item in &capabilities.capabilities {
        if !valid_token(&item.id)
            || item.name.is_empty()
            || item.name.len() > 80
            || !valid_token(&item.state)
            || item.authorization.is_empty()
            || item.authorization.len() > 80
            || item.name.chars().any(|ch| ch.is_control())
            || item.authorization.chars().any(|ch| ch.is_control())
        {
            return Err(Failure::Malformed("malformed_capabilities"));
        }
    }
    Ok(capabilities)
}

fn poll_with_config(config: &ClientConfig) -> ConversationServiceStatus {
    let polled_at_ms = now_ms();
    let result = (|| -> Result<ConversationServiceStatus, Failure> {
        let status = parse_status(query(config, "status")?)?;
        let capabilities = parse_capabilities(query(config, "capabilities")?)?;
        let received_at_ms = now_ms();
        let updated_ms =
            timestamp_ms(&status.updated_at).ok_or(Failure::Malformed("malformed_status"))?;
        let age = received_at_ms - updated_ms;
        let stale = age > HEALTH_STALE_AFTER_MS || age < -FUTURE_SKEW_MS;
        let operational = !stale
            && status.state == "ready"
            && status.listener_lock == "held"
            && capabilities
                .capabilities
                .iter()
                .any(|item| item.implemented);
        Ok(ConversationServiceStatus {
            connection: if stale { "stale" } else { "connected" }.to_owned(),
            reason: if stale {
                Some("health_stale".to_owned())
            } else {
                None
            },
            protocol_version: Some(status.version),
            polled_at_ms,
            heartbeat_age_ms: Some(age),
            heartbeat_fresh: Some(!stale),
            service_updated_at: Some(status.updated_at),
            label: Some(status.label),
            identifier: Some(status.identifier),
            state: Some(status.state),
            service_reason: Some(status.reason),
            launch_attempt: Some(status.launch_attempt),
            listener_lock: Some(status.listener_lock),
            refresh_failure_count: (status.refresh_status != "none")
                .then_some(status.refresh_failure_count),
            refresh_status: Some(if stale {
                "stale".into()
            } else {
                status.refresh_status
            }),
            refresh_last_success_at: status.refresh_last_success_at,
            refresh_last_observed_at: status.refresh_last_observed_at,
            capabilities: capabilities
                .capabilities
                .into_iter()
                .map(|item| CapabilityView {
                    id: item.id,
                    name: item.name,
                    state: item.state,
                    read_only: item.read_only,
                    implemented: item.implemented,
                    authorization: item.authorization,
                })
                .collect(),
            operational,
            failure_side: None,
            verification_stage: None,
            os_status: None,
        })
    })();
    result.unwrap_or_else(|failure| {
        let mut report = ConversationServiceStatus::failure(
            failure.connection(),
            &failure.reason(),
            polled_at_ms,
        );
        report.protocol_version = failure.protocol_version();
        if let Failure::Unauthorized(details) = &failure {
            report.failure_side = Some(details.side.to_owned());
            report.verification_stage = details.stage.map(str::to_owned);
            report.os_status = details.os_status;
        }
        report
    })
}

pub fn poll() -> ConversationServiceStatus {
    poll_with_config(&ClientConfig::production())
}

#[tauri::command]
pub async fn conversation_service_status() -> ConversationServiceStatus {
    tauri::async_runtime::spawn_blocking(poll)
        .await
        .unwrap_or_else(|_| {
            ConversationServiceStatus::failure("unavailable", "worker_failed", now_ms())
        })
}

// MARK: macOS peer code-signature verification

#[cfg(target_os = "macos")]
mod macos_peer {
    use super::*;

    type CFTypeRef = *const c_void;
    type CFStringRef = *const c_void;
    type CFDataRef = *const c_void;
    type CFDictionaryRef = *const c_void;
    type SecCodeRef = *const c_void;
    type SecRequirementRef = *const c_void;

    const SOL_LOCAL: i32 = 0;
    const LOCAL_PEERTOKEN: i32 = 0x006;
    const TOKEN_BYTES: usize = 32;
    const CF_UTF8_ENCODING: u32 = 0x0800_0100;

    #[link(name = "CoreFoundation", kind = "framework")]
    unsafe extern "C" {
        fn CFDataCreate(allocator: CFTypeRef, bytes: *const u8, length: isize) -> CFDataRef;
        fn CFDictionaryCreate(
            allocator: CFTypeRef,
            keys: *const CFTypeRef,
            values: *const CFTypeRef,
            num_values: isize,
            key_callbacks: *const c_void,
            value_callbacks: *const c_void,
        ) -> CFDictionaryRef;
        fn CFStringCreateWithCString(
            allocator: CFTypeRef,
            c_str: *const c_char,
            encoding: u32,
        ) -> CFStringRef;
        fn CFRelease(value: CFTypeRef);
    }

    // Signatures verified against the installed macOS SDK headers:
    // SecCodeCopyGuestWithAttributes(SecCodeRef host, CFDictionaryRef attributes,
    //   SecCSFlags flags, SecCodeRef *guest)
    // SecRequirementCreateWithString(CFStringRef text, SecCSFlags flags,
    //   SecRequirementRef *requirement)
    // SecCodeCheckValidity(SecCodeRef code, SecCSFlags flags,
    //   SecRequirementRef requirement)
    #[link(name = "Security", kind = "framework")]
    unsafe extern "C" {
        static kSecGuestAttributeAudit: CFTypeRef;
        fn SecCodeCopyGuestWithAttributes(
            host: SecCodeRef,
            attributes: CFDictionaryRef,
            flags: u32,
            guest: *mut SecCodeRef,
        ) -> i32;
        fn SecRequirementCreateWithString(
            text: CFStringRef,
            flags: u32,
            requirement: *mut SecRequirementRef,
        ) -> i32;
        fn SecCodeCheckValidity(
            code: SecCodeRef,
            flags: u32,
            requirement: SecRequirementRef,
        ) -> i32;
    }

    unsafe extern "C" {
        fn getsockopt(
            socket: i32,
            level: i32,
            option_name: i32,
            option_value: *mut c_void,
            option_len: *mut u32,
        ) -> i32;
    }

    // A bounded failure category plus the relevant OSStatus value. Raw audit
    // tokens, paths and peer data are never retained or logged.
    #[derive(Debug, Clone, Copy, PartialEq, Eq)]
    pub(super) struct PeerVerifyFailure {
        pub(super) stage: &'static str,
        pub(super) os_status: Option<i32>,
    }

    impl PeerVerifyFailure {
        fn new(stage: &'static str) -> Self {
            Self {
                stage,
                os_status: None,
            }
        }

        fn os(stage: &'static str, os_status: i32) -> Self {
            Self {
                stage,
                os_status: Some(os_status),
            }
        }

        pub(super) fn reason(&self) -> &'static str {
            match self.stage {
                "peer_token" | "peer_token_length" => "service_peer_token_unavailable",
                "guest_lookup" => "service_peer_lookup_failed",
                "requirement_compile" => "service_peer_requirement_failed",
                "validity" => "peer_signature_mismatch",
                _ => "service_peer_verification_failed",
            }
        }
    }

    pub(super) fn verify_peer_cdhash(fd: i32, pin: &str) -> Result<(), PeerVerifyFailure> {
        let mut token = [0u8; TOKEN_BYTES];
        let mut length = TOKEN_BYTES as u32;
        // SAFETY: the buffer and length pointers are valid stack values.
        let token_status = unsafe {
            getsockopt(
                fd,
                SOL_LOCAL,
                LOCAL_PEERTOKEN,
                token.as_mut_ptr().cast::<c_void>(),
                &mut length,
            )
        };
        if token_status != 0 {
            return Err(PeerVerifyFailure::new("peer_token"));
        }
        if length as usize != TOKEN_BYTES {
            return Err(PeerVerifyFailure::new("peer_token_length"));
        }
        let requirement_text = format!("cdhash H\"{pin}\"");
        let Ok(requirement_c) = CString::new(requirement_text) else {
            return Err(PeerVerifyFailure::new("requirement_text"));
        };
        // SAFETY: all CoreFoundation objects are checked and released below.
        unsafe {
            let data = CFDataCreate(std::ptr::null(), token.as_ptr(), token.len() as isize);
            if data.is_null() {
                return Err(PeerVerifyFailure::new("cf_data_allocation"));
            }
            let keys = [kSecGuestAttributeAudit];
            let values = [data as CFTypeRef];
            let dictionary = CFDictionaryCreate(
                std::ptr::null(),
                keys.as_ptr(),
                values.as_ptr(),
                1,
                std::ptr::null(),
                std::ptr::null(),
            );
            if dictionary.is_null() {
                CFRelease(data);
                return Err(PeerVerifyFailure::new("cf_dictionary_allocation"));
            }
            let text = CFStringCreateWithCString(
                std::ptr::null(),
                requirement_c.as_ptr(),
                CF_UTF8_ENCODING,
            );
            if text.is_null() {
                CFRelease(dictionary);
                CFRelease(data);
                return Err(PeerVerifyFailure::new("cf_string_allocation"));
            }
            let mut code: SecCodeRef = std::ptr::null();
            let mut requirement: SecRequirementRef = std::ptr::null();
            let copied = SecCodeCopyGuestWithAttributes(std::ptr::null(), dictionary, 0, &mut code);
            if copied != 0 {
                CFRelease(text);
                CFRelease(dictionary);
                CFRelease(data);
                return Err(PeerVerifyFailure::os("guest_lookup", copied));
            }
            if code.is_null() {
                CFRelease(text);
                CFRelease(dictionary);
                CFRelease(data);
                return Err(PeerVerifyFailure::os("guest_lookup", -1));
            }
            let created = SecRequirementCreateWithString(text, 0, &mut requirement);
            if created != 0 || requirement.is_null() {
                CFRelease(code);
                CFRelease(text);
                CFRelease(dictionary);
                CFRelease(data);
                return Err(PeerVerifyFailure::os(
                    "requirement_compile",
                    if created != 0 { created } else { -1 },
                ));
            }
            let checked = SecCodeCheckValidity(code, 0, requirement);
            CFRelease(requirement);
            CFRelease(code);
            CFRelease(text);
            CFRelease(dictionary);
            CFRelease(data);
            if checked != 0 {
                return Err(PeerVerifyFailure::os("validity", checked));
            }
            Ok(())
        }
    }
}

#[cfg(target_os = "macos")]
fn verify_peer_cdhash(fd: i32, pin: &str) -> Result<(), macos_peer::PeerVerifyFailure> {
    macos_peer::verify_peer_cdhash(fd, pin)
}

unsafe extern "C" {
    fn geteuid() -> u32;
    #[cfg(target_os = "macos")]
    fn getpeereid(socket: i32, uid: *mut u32, gid: *mut u32) -> i32;
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::io::BufRead;
    use std::os::unix::fs::PermissionsExt;
    use std::os::unix::net::UnixListener;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::mpsc;
    use std::thread;

    static TEMP_COUNTER: AtomicUsize = AtomicUsize::new(0);

    struct MockService {
        path: String,
        directory: std::path::PathBuf,
        stop: std::sync::Arc<std::sync::atomic::AtomicBool>,
        join: Option<thread::JoinHandle<()>>,
    }

    impl MockService {
        fn start(
            directory: std::path::PathBuf,
            handler: impl Fn(&str, usize) -> Option<Vec<u8>> + Send + 'static,
        ) -> Self {
            let path = directory
                .join("management.sock")
                .to_string_lossy()
                .into_owned();
            let listener = UnixListener::bind(&path).expect("bind mock socket");
            fs::set_permissions(&path, fs::Permissions::from_mode(0o600)).expect("socket mode");
            let stop = std::sync::Arc::new(std::sync::atomic::AtomicBool::new(false));
            let stop_thread = stop.clone();
            let join = thread::spawn(move || {
                for (index, incoming) in listener.incoming().enumerate() {
                    if stop_thread.load(std::sync::atomic::Ordering::SeqCst) {
                        break;
                    }
                    let Ok(mut stream) = incoming else { break };
                    let request = {
                        let mut request = String::new();
                        let mut reader = std::io::BufReader::new(&stream);
                        let mut line = String::new();
                        while reader.read_line(&mut line).unwrap_or(0) > 0 {
                            request.push_str(&line);
                            line.clear();
                        }
                        request
                    };
                    if let Some(response) = handler(&request, index) {
                        let _ = stream.write_all(&response);
                        let _ = stream.shutdown(Shutdown::Write);
                    }
                }
            });
            Self {
                path,
                directory,
                stop,
                join: Some(join),
            }
        }

        fn config(&self) -> ClientConfig {
            ClientConfig {
                socket_path: self.path.clone(),
                local_uid: effective_uid(),
                expected_peer_uid: effective_uid(),
                expected_peer_pin: None,
                verify_peer_signature: false,
                timeout: Duration::from_millis(200),
            }
        }
    }

    impl Drop for MockService {
        fn drop(&mut self) {
            self.stop.store(true, std::sync::atomic::Ordering::SeqCst);
            let _ = UnixStream::connect(&self.path);
            if let Some(join) = self.join.take() {
                let _ = join.join();
            }
            let _ = fs::remove_dir_all(&self.directory);
        }
    }

    fn temp_dir() -> std::path::PathBuf {
        let count = TEMP_COUNTER.fetch_add(1, Ordering::SeqCst);
        let path =
            std::path::PathBuf::from(format!("/tmp/aegis-sc-{}-{count}", std::process::id()));
        fs::create_dir(&path).expect("create temp dir");
        fs::set_permissions(&path, fs::Permissions::from_mode(0o700)).expect("temp mode");
        path
    }

    fn format_utc_ms(milliseconds: i64) -> String {
        let total_seconds = milliseconds.div_euclid(1_000);
        let millis = milliseconds.rem_euclid(1_000);
        let days = total_seconds.div_euclid(86_400);
        let seconds = total_seconds.rem_euclid(86_400);
        let z = days + 719_468;
        let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
        let doe = z - era * 146_097;
        let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
        let y = yoe + era * 400;
        let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
        let mp = (5 * doy + 2) / 153;
        let d = doy - (153 * mp + 2) / 5 + 1;
        let m = mp + if mp < 10 { 3 } else { -9 };
        let year = y + if m <= 2 { 1 } else { 0 };
        format!(
            "{year:04}-{m:02}-{d:02}T{:02}:{:02}:{:02}.{millis:03}Z",
            seconds / 3_600,
            (seconds % 3_600) / 60,
            seconds % 60
        )
    }

    fn current_timestamp() -> String {
        format_utc_ms(now_ms())
    }

    fn status_json(updated_at: &str, state: &str, reason: &str, attempt: u32) -> String {
        format!(
            concat!(
                "{{\"version\":1,\"result\":\"ok\",\"command\":\"status\",",
                "\"label\":\"com.aegis.conversation.service\",",
                "\"identifier\":\"com.aegis.conversation.service\",",
                "\"state\":\"{}\",\"reason\":\"{}\",\"updatedAt\":\"{}\",",
                "\"launchAttempt\":{},\"listenerLock\":\"held\",\"capabilityCount\":2,",
                "\"refreshStatus\":\"none\",\"refreshFailureCount\":0}}"
            ),
            state, reason, updated_at, attempt
        )
    }

    #[test]
    fn refresh_timestamp_pair_is_checked_without_a_socket() {
        let now = "2026-12-17T12:00:00.250Z";
        let mut value: serde_json::Value =
            serde_json::from_str(&status_json(now, "ready", "none", 1)).unwrap();
        assert!(parse_status(value.clone()).is_ok());
        value["refreshStatus"] = "current".into();
        value["refreshLastSuccessAt"] = now.into();
        assert!(parse_status(value.clone()).is_err());
        value["refreshLastObservedAt"] = now.into();
        assert!(parse_status(value.clone()).is_ok());
        value["refreshLastObservedAt"] = "2026-12-17T12:01:00.000Z".into();
        assert!(parse_status(value).is_err());
    }

    fn capabilities_json() -> String {
        concat!(
            "{\"version\":1,\"result\":\"ok\",\"command\":\"capabilities\",\"capabilities\":[",
            "{\"id\":\"crimson.snapshot\",\"name\":\"Crimson Hour snapshot\",",
            "\"state\":\"not_approved\",\"readOnly\":true,\"implemented\":true,",
            "\"authorization\":\"Authorized iMessage sender\"},",
            "{\"id\":\"local.inference\",\"name\":\"Local inference\",",
            "\"state\":\"unimplemented\",\"readOnly\":true,\"implemented\":false,",
            "\"authorization\":\"Separately approved local runner\"}]}"
        )
        .to_owned()
    }

    fn ok_handler(request: &str, index: usize) -> Option<Vec<u8>> {
        if !request.contains("\"command\":\"status\"")
            && !request.contains("\"command\":\"capabilities\"")
        {
            return None;
        }
        let _ = index;
        if request.contains("\"command\":\"status\"") {
            Some(status_json(&current_timestamp(), "ready", "none", 1).into_bytes())
        } else {
            Some(capabilities_json().into_bytes())
        }
    }

    #[test]
    fn timestamp_parser_accepts_fixed_utc_and_rejects_malformed() {
        assert_eq!(timestamp_ms("1970-01-01T00:00:00.000Z"), Some(0));
        assert_eq!(
            timestamp_ms("2026-12-17T12:00:00.250Z"),
            Some(1_797_508_800_250)
        );
        assert_eq!(
            timestamp_ms("2026-12-17T12:00:00Z"),
            Some(1_797_508_800_000)
        );
        assert_eq!(timestamp_ms("2026-13-17T12:00:00.000Z"), None);
        assert_eq!(timestamp_ms("not-a-date"), None);
    }

    #[test]
    fn pin_validation_is_exact_lowercase_hex() {
        assert!(valid_pin(&"a".repeat(40)));
        assert!(!valid_pin(&"A".repeat(40)));
        assert!(!valid_pin("short"));
    }

    #[test]
    fn missing_socket_is_offline_and_not_operational() {
        let config = ClientConfig {
            socket_path: "/tmp/aegis-service-client-missing-socket".to_owned(),
            local_uid: effective_uid(),
            expected_peer_uid: effective_uid(),
            expected_peer_pin: None,
            verify_peer_signature: false,
            timeout: Duration::from_millis(100),
        };
        let report = poll_with_config(&config);
        assert_eq!(report.connection, "offline");
        assert!(!report.operational);
        assert!(report.state.is_none());
        assert!(report.capabilities.is_empty());
    }

    #[test]
    fn connected_service_returns_typed_status_and_capabilities() {
        let mock = MockService::start(temp_dir(), ok_handler);
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "connected", "{report:?}");
        assert_eq!(report.protocol_version, Some(1));
        assert_eq!(report.label.as_deref(), Some(SERVICE_LABEL));
        assert_eq!(report.state.as_deref(), Some("ready"));
        assert_eq!(report.launch_attempt, Some(1));
        assert_eq!(report.listener_lock.as_deref(), Some("held"));
        assert_eq!(report.capabilities.len(), 2);
        assert_eq!(report.capabilities[0].id, "crimson.snapshot");
        assert_eq!(report.capabilities[0].state, "not_approved");
        assert_eq!(report.heartbeat_fresh, Some(true));
        assert!(report.operational);
    }

    #[test]
    fn malformed_response_is_classified() {
        let mock = MockService::start(temp_dir(), |_, _| Some(b"not json".to_vec()));
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "malformed_response");
        assert_eq!(report.reason.as_deref(), Some("invalid_json"));
        assert!(!report.operational);
    }

    #[test]
    fn incompatible_protocol_is_classified_with_observed_version() {
        let mock = MockService::start(temp_dir(), |_, _| {
            Some(b"{\"version\":2,\"result\":\"ok\",\"command\":\"status\"}".to_vec())
        });
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "incompatible_protocol");
        assert_eq!(report.protocol_version, Some(2));
        assert!(!report.operational);
    }

    #[test]
    fn stale_health_is_never_reported_as_current_or_operational() {
        let mock = MockService::start(temp_dir(), |request, _| {
            if request.contains("\"status\"") {
                Some(status_json("2020-01-01T00:00:00.000Z", "ready", "none", 1).into_bytes())
            } else {
                Some(capabilities_json().into_bytes())
            }
        });
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "stale");
        assert_eq!(report.reason.as_deref(), Some("health_stale"));
        assert_eq!(report.heartbeat_fresh, Some(false));
        assert!(!report.operational);
        assert_eq!(report.state.as_deref(), Some("ready"));
    }

    #[test]
    fn timeout_maps_to_explicit_timeout_state() {
        let mock = MockService::start(temp_dir(), |_, _| {
            thread::sleep(Duration::from_millis(400));
            Some(status_json(&current_timestamp(), "ready", "none", 1).into_bytes())
        });
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "timeout");
        assert_eq!(report.reason.as_deref(), Some("response_timeout"));
        assert!(!report.operational);
    }

    #[test]
    fn unexpected_disconnect_is_explicit() {
        let mock = MockService::start(temp_dir(), |_, _| None);
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "disconnected");
        assert_eq!(report.reason.as_deref(), Some("unexpected_disconnect"));
        assert!(!report.operational);
    }

    #[test]
    fn unauthorized_denial_is_explicit_and_clears_snapshot_data() {
        let mock = MockService::start(temp_dir(), |_, _| {
            Some(b"{\"reason\":\"unauthorized_peer\",\"result\":\"denied\",\"version\":1}".to_vec())
        });
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "unauthorized");
        assert_eq!(report.reason.as_deref(), Some("unauthorized_peer"));
        assert_eq!(
            report.failure_side.as_deref(),
            Some(SIDE_CLIENT_AUTHORIZATION)
        );
        assert_eq!(report.verification_stage.as_deref(), Some("service_denial"));
        assert_eq!(report.os_status, None);
        assert!(report.state.is_none());
        assert!(!report.operational);
    }

    #[test]
    fn unconfigured_denial_is_a_service_side_client_authorization_failure() {
        let mock = MockService::start(temp_dir(), |_, _| {
            Some(b"{\"reason\":\"unconfigured\",\"result\":\"denied\",\"version\":1}".to_vec())
        });
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "unauthorized");
        assert_eq!(
            report.reason.as_deref(),
            Some("service_policy_unconfigured")
        );
        assert_eq!(
            report.failure_side.as_deref(),
            Some(SIDE_CLIENT_AUTHORIZATION)
        );
        assert!(!report.operational);
    }

    #[test]
    fn failed_recovery_is_visible_and_not_operational() {
        let mock = MockService::start(temp_dir(), |request, _| {
            if request.contains("\"status\"") {
                Some(
                    status_json(&current_timestamp(), "crash_loop_stopped", "crash_loop", 6)
                        .into_bytes(),
                )
            } else {
                Some(capabilities_json().into_bytes())
            }
        });
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "connected");
        assert_eq!(report.state.as_deref(), Some("crash_loop_stopped"));
        assert_eq!(report.service_reason.as_deref(), Some("crash_loop"));
        assert_eq!(report.launch_attempt, Some(6));
        assert!(!report.operational);
    }

    #[test]
    fn reconnection_recovers_after_service_starts() {
        let directory = temp_dir();
        let config = ClientConfig {
            socket_path: directory
                .join("management.sock")
                .to_string_lossy()
                .into_owned(),
            local_uid: effective_uid(),
            expected_peer_uid: effective_uid(),
            expected_peer_pin: None,
            verify_peer_signature: false,
            timeout: Duration::from_millis(200),
        };
        let first = poll_with_config(&config);
        assert_eq!(first.connection, "offline");
        let mock = MockService::start(directory, ok_handler);
        let second = poll_with_config(&mock.config());
        assert_eq!(second.connection, "connected");
        assert_eq!(second.state.as_deref(), Some("ready"));
    }

    #[test]
    fn production_config_pins_fixed_boundary_and_fails_closed_on_bad_pin() {
        let config = ClientConfig::production();
        assert_eq!(config.socket_path, SERVICE_SOCKET);
        assert_eq!(config.local_uid, COMMAND_CENTER_UID);
        assert_eq!(config.expected_peer_uid, SERVICE_UID);
        assert!(config.verify_peer_signature);
        match option_env!("AEGIS_SERVICE_CDHASH_PIN") {
            Some(value) if valid_pin(value) => {
                assert_eq!(config.expected_peer_pin.as_deref(), Some(value));
            }
            _ => assert!(config.expected_peer_pin.is_none()),
        }
    }

    #[test]
    fn symlinked_socket_path_is_unavailable() {
        let directory = temp_dir();
        let target = directory.join("target");
        fs::write(&target, b"").expect("target");
        let link = directory.join("management.sock");
        std::os::unix::fs::symlink(&target, &link).expect("symlink");
        let config = ClientConfig {
            socket_path: link.to_string_lossy().into_owned(),
            local_uid: effective_uid(),
            expected_peer_uid: effective_uid(),
            expected_peer_pin: None,
            verify_peer_signature: false,
            timeout: Duration::from_millis(100),
        };
        let report = poll_with_config(&config);
        assert_eq!(report.connection, "unavailable");
        assert_eq!(report.reason.as_deref(), Some("socket_path_unsafe"));
        let _ = fs::remove_dir_all(&directory);
    }

    #[test]
    fn unsafe_socket_directory_mode_is_unavailable() {
        let directory = temp_dir();
        let mock = MockService::start(directory, ok_handler);
        fs::set_permissions(&mock.directory, fs::Permissions::from_mode(0o755))
            .expect("directory mode");
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "unavailable");
        assert_eq!(report.reason.as_deref(), Some("socket_directory_unsafe"));
    }

    #[test]
    fn unsafe_socket_permissions_are_unavailable() {
        let directory = temp_dir();
        let mock = MockService::start(directory, ok_handler);
        fs::set_permissions(&mock.path, fs::Permissions::from_mode(0o666)).expect("chmod socket");
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "unavailable");
        assert_eq!(report.reason.as_deref(), Some("socket_permissions"));
        assert!(!report.operational);
    }

    #[test]
    fn mismatched_peer_uid_is_unauthorized() {
        let mock = MockService::start(temp_dir(), ok_handler);
        let mut config = mock.config();
        config.expected_peer_uid = effective_uid().wrapping_add(1);
        let report = poll_with_config(&config);
        assert_eq!(report.connection, "unauthorized");
        assert_eq!(report.reason.as_deref(), Some("socket_owner_mismatch"));
    }

    #[test]
    fn unconfigured_signature_pin_fails_closed_after_connect() {
        let mock = MockService::start(temp_dir(), ok_handler);
        let mut config = mock.config();
        config.verify_peer_signature = true;
        config.expected_peer_pin = None;
        let report = poll_with_config(&config);
        assert_eq!(report.connection, "unauthorized");
        assert_eq!(report.reason.as_deref(), Some("service_pin_unconfigured"));
        assert_eq!(
            report.failure_side.as_deref(),
            Some(SIDE_SERVICE_AUTHENTICATION)
        );
        assert_eq!(report.verification_stage.as_deref(), Some("service_pin"));
        assert!(!report.operational);
    }

    #[test]
    fn wrong_exact_peer_cdhash_pin_is_unauthorized() {
        let mock = MockService::start(temp_dir(), ok_handler);
        let mut config = mock.config();
        config.verify_peer_signature = true;
        config.expected_peer_pin = Some("a".repeat(40));
        let report = poll_with_config(&config);
        assert_eq!(report.connection, "unauthorized");
        assert_eq!(
            report.failure_side.as_deref(),
            Some(SIDE_SERVICE_AUTHENTICATION)
        );
        assert!(report.verification_stage.is_some());
        assert!(
            report.reason.as_deref() == Some("peer_signature_mismatch")
                || report
                    .reason
                    .as_deref()
                    .is_some_and(|reason| reason.starts_with("service_peer_"))
        );
        assert!(!report.operational);
        // When the test binary is signed, the pin mismatch reaches the
        // requirement check and records the exact Security.framework status.
        if report.verification_stage.as_deref() == Some("validity") {
            assert_eq!(report.os_status, Some(-67050));
        }
    }

    #[test]
    #[ignore = "requires signed peer fixtures; run peer-auth-qualification.sh"]
    fn signed_peer_verification_qualification() {
        let socket = std::env::var("AEGIS_PEER_AUTH_SOCKET").expect("signed peer socket");
        let pin = std::env::var("AEGIS_PEER_AUTH_PIN").expect("signed peer pin");
        let wrong_pin = std::env::var("AEGIS_PEER_AUTH_WRONG_PIN").expect("wrong pin");

        let stream = UnixStream::connect(&socket).expect("connect signed peer");
        assert_eq!(
            verify_peer_cdhash(stream.as_raw_fd(), &pin),
            Ok(()),
            "exact signed peer CDHash must verify"
        );
        drop(stream);

        let stream = UnixStream::connect(&socket).expect("connect signed peer second");
        let failure =
            verify_peer_cdhash(stream.as_raw_fd(), &wrong_pin).expect_err("wrong pin must fail");
        assert_eq!(failure.stage, "validity");
        assert_eq!(failure.os_status, Some(-67050));
        assert_eq!(failure.reason(), "peer_signature_mismatch");
        drop(stream);

        if let (Ok(unreadable_socket), Ok(unreadable_pin)) = (
            std::env::var("AEGIS_PEER_AUTH_UNREADABLE_SOCKET"),
            std::env::var("AEGIS_PEER_AUTH_UNREADABLE_PIN"),
        ) {
            let stream =
                UnixStream::connect(&unreadable_socket).expect("connect unreadable signed peer");
            let failure = verify_peer_cdhash(stream.as_raw_fd(), &unreadable_pin)
                .expect_err("unreadable peer binary must fail closed");
            assert_eq!(failure.stage, "guest_lookup");
            assert_eq!(failure.os_status, Some(100013));
            assert_eq!(failure.reason(), "service_peer_lookup_failed");
        }
    }

    #[test]
    fn malformed_status_fields_are_rejected() {
        let mock = MockService::start(temp_dir(), |_, _| {
            Some(b"{\"version\":1,\"result\":\"ok\",\"command\":\"status\"}".to_vec())
        });
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "malformed_response");
        assert!(!report.operational);
    }

    #[test]
    fn mock_server_handles_both_requests_on_separate_connections() {
        let (tx, rx) = mpsc::channel();
        let mock = MockService::start(temp_dir(), move |request, index| {
            let _ = tx.send(index);
            ok_handler(request, index)
        });
        let report = poll_with_config(&mock.config());
        assert_eq!(report.connection, "connected");
        let first = rx
            .recv_timeout(Duration::from_secs(1))
            .expect("first request");
        let second = rx
            .recv_timeout(Duration::from_secs(1))
            .expect("second request");
        assert_eq!((first, second), (0, 1));
    }
}
