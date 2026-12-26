use serde::Serialize;
use std::net::{SocketAddr, TcpStream};
use std::time::Duration;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalService {
    id: &'static str,
    name: &'static str,
    description: &'static str,
    port: u16,
    running: bool,
    endpoint: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ServiceReport {
    services: Vec<LocalService>,
    running_count: usize,
    total_count: usize,
}

fn is_listening(port: u16) -> bool {
    let timeout = Duration::from_millis(250);

    let addresses = [
        SocketAddr::from(([127, 0, 0, 1], port)),
        SocketAddr::from(([0, 0, 0, 0, 0, 0, 0, 1], port)),
    ];

    addresses.iter().any(|address| {
        TcpStream::connect_timeout(address, timeout).is_ok()
    })
}

fn inspect_service(
    id: &'static str,
    name: &'static str,
    description: &'static str,
    port: u16,
) -> LocalService {
    LocalService {
        id,
        name,
        description,
        port,
        running: is_listening(port),
        endpoint: format!("http://localhost:{port}"),
    }
}

#[tauri::command]
pub async fn get_service_status() -> Result<ServiceReport, String> {
    tauri::async_runtime::spawn_blocking(|| {
        let services = vec![
            inspect_service(
                "ollama",
                "Ollama AI Engine",
                "Local AI inference",
                11434,
            ),
            inspect_service(
                "aegis",
                "AEGIS Development",
                "Tauri frontend development server",
                1420,
            ),
            inspect_service(
                "gods-eye",
                "God's Eye View",
                "Geospatial intelligence platform",
                4173,
            ),
        ];

        let running_count = services
            .iter()
            .filter(|service| service.running)
            .count();

        let total_count = services.len();

        ServiceReport {
            services,
            running_count,
            total_count,
        }
    })
    .await
    .map_err(|error| error.to_string())
}
