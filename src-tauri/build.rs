fn main() {
    println!("cargo:rerun-if-env-changed=AEGIS_SERVICE_CDHASH_PIN");
    tauri_build::build()
}
