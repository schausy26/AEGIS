use std::process::Command;
use sysinfo::Networks;

#[derive(serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct NetworkAdapter {
    name: String,
    category: String,
    is_primary: bool,
    is_up: Option<bool>,
    link_active: Option<bool>,
    total_received_bytes: u64,
    total_transmitted_bytes: u64,
}

fn command_output(program: &str, args: &[&str]) -> Option<String> {
    let result = Command::new(program).args(args).output().ok()?;
    if !result.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&result.stdout).into_owned())
}

fn primary_interface() -> Option<String> {
    let text = command_output("/sbin/route", &["-n", "get", "default"])?;
    text.lines()
        .find_map(|line| line.trim().strip_prefix("interface:"))
        .map(|name| name.trim().to_owned())
}

fn classify(name: &str) -> &'static str {
    match name {
        "en0" => "Wi-Fi / Ethernet",
        "lo0" => "Loopback",
        "bridge0" => "Network bridge",
        "awdl0" => "Apple Wireless Direct Link",
        "llw0" => "Apple low-latency wireless",
        _ if name.starts_with("utun") => "Virtual tunnel",
        _ if name.starts_with("en") => "Ethernet / Thunderbolt",
        _ if name.starts_with("anpi") => "Apple network interface",
        _ if name.starts_with("ap") => "Apple wireless interface",
        _ => "Other interface",
    }
}

fn interface_status(text: &str, name: &str) -> (Option<bool>, Option<bool>) {
    let header = format!("{name}:");
    let mut lines = text.lines();

    while let Some(line) = lines.next() {
        if line.starts_with(&header) {
            let up = line
                .split('<')
                .nth(1)
                .and_then(|flags| flags.split('>').next())
                .map(|flags| flags.split(',').any(|flag| flag == "UP"));

            let mut active = None;

            for detail in lines.by_ref() {
                if !detail.starts_with('\t') && !detail.starts_with(' ') {
                    break;
                }
                if let Some(status) = detail.trim().strip_prefix("status: ") {
                    active = Some(status == "active");
                }
            }

            return (up, active);
        }
    }

    (None, None)
}

#[tauri::command]
pub fn get_network_inventory() -> Vec<NetworkAdapter> {
    let networks = Networks::new_with_refreshed_list();
    let default = primary_interface();
    let ifconfig = command_output("/sbin/ifconfig", &["-a"]);

    let mut adapters: Vec<NetworkAdapter> = networks
        .iter()
        .map(|(name, network)| {
            let (is_up, link_active) = ifconfig
                .as_deref()
                .map(|text| interface_status(text, name))
                .unwrap_or((None, None));

            NetworkAdapter {
                name: name.clone(),
                category: classify(name).to_owned(),
                is_primary: default.as_deref() == Some(name.as_str()),
                is_up,
                link_active,
                total_received_bytes: network.total_received(),
                total_transmitted_bytes: network.total_transmitted(),
            }
        })
        .collect();

    adapters.sort_by(|a, b| {
        b.is_primary
            .cmp(&a.is_primary)
            .then_with(|| a.name.cmp(&b.name))
    });

    adapters
}
