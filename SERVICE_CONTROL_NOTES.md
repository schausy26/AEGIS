# Service Control Center

God's Eye supports Start, Stop, Restart, and Open. Stop and Restart require frontend confirmation and a backend confirmation flag. Operations are serialized. Shutdown waits up to 10 seconds for port release; startup waits up to 10 seconds for a listener owned by the spawned PID. Unknown port owners are rejected. No force-kill fallback exists. Existing relative-path Vite launches are recognized only with the expected working directory and host/port arguments.

Ollama supports Start and Open through the installed macOS app. Both preserve the CORE UUID/model-directory checks and reject unexpected port owners. Startup waits up to 15 seconds for the expected listener. Ollama Stop and Restart remain unavailable.

Activity results persist as JSON lines in the Tauri application local-data directory, service-activity.jsonl. The UI displays the latest 200 entries, including errors. Failure to open the log prevents the action. Failure to save after an action is reported explicitly. Logs reject external-volume paths and symbolic-link log files. God's Eye stdout/stderr append to ~/Library/Logs/aegis-gods-eye.log.

Emergency Diagnostics is an on-demand read-only page checking both external volume UUIDs and the two service process owners. An absent service is marked for attention, not automatically started. No repairs, drive writes, unmounts, or process termination occur during diagnostics. A listener check does not establish HTTP/application health.

Validation: npm run build; cargo test --manifest-path src-tauri/Cargo.toml; npm run tauri build -- --no-bundle. The explicitly approved live lifecycle test passed: initial start, idempotent start, restart replacing PID 38230 with 38274, graceful stop with port release, and idempotent stop. The test is ignored by default and requires separate approval to run again; ordinary tests never terminate real services. Ollama remained running. Frontend production output currently emits a chunk-size warning. Repository-wide cargo fmt --check has pre-existing differences; touched Rust modules are formatted individually.
