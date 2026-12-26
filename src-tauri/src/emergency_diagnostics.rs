use serde::Serialize;
#[derive(Serialize)]
pub struct Check {
    name: String,
    status: String,
    detail: String,
}
#[tauri::command]
pub async fn run_emergency_diagnostics() -> Result<Vec<Check>, String> {
    tauri::async_runtime::spawn_blocking(|| {
        let mut checks = Vec::new();
        for (name, result) in [
            (
                "AEGIS-CORE identity",
                crate::storage_identity::verify_drive("core"),
            ),
            (
                "AEGIS-VAULT identity",
                crate::storage_identity::verify_drive("vault"),
            ),
            (
                "Ollama process",
                crate::service_control::verify_ollama_owner()
                    .and_then(|p| p.map(|_| ()).ok_or("No listener on port 11434".into())),
            ),
            (
                "God's Eye process",
                crate::service_control::verify_gods_eye_owner()
                    .and_then(|p| p.map(|_| ()).ok_or("No listener on port 4173".into())),
            ),
        ] {
            checks.push(Check {
                name: name.into(),
                status: if result.is_ok() { "pass" } else { "attention" }.into(),
                detail: result.err().unwrap_or("Verified".into()),
            });
        }
        checks
    })
    .await
    .map_err(|e| e.to_string())
}
