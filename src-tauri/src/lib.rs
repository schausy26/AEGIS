mod battery;
mod command_palette;
mod conversation_service;
mod hardware;
mod memory_diagnostics;
mod native_command;
mod network_inventory;
mod recorder;
mod telemetry;

#[cfg_attr(mobile, tauri::mobile_entry_point)]
pub fn run() {
    tauri::Builder::default()
        .manage(telemetry::initial_state())
        .setup(recorder::setup)
        .invoke_handler(tauri::generate_handler![
            telemetry::get_system_stats,
            battery::get_battery_stats,
            hardware::get_hardware_info,
            memory_diagnostics::get_memory_diagnostics,
            network_inventory::get_network_inventory,
            recorder::recorder_events,
            recorder::recorder_settings,
            recorder::set_recorder_settings,
            recorder::record_navigation,
            command_palette::run_approved_command,
            conversation_service::conversation_service_status
        ])
        .run(tauri::generate_context!())
        .expect("error while running AEGIS");
}
