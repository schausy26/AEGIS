# AEGIS agent instructions

Read README.md, ARCHITECTURE.md, and CONTRIBUTING.md before editing.

- Budget: $0 additional spending. No paid APIs, metered services, trials, or billing setup.
- No Ollama installation, model download, or local inference activation until the user changes this constraint.
- Check tools and caches before proposing installations; ask before installing anything.
- Native sensor readings only. Explicitly label unavailable, stale, estimated, and planned states.
- No arbitrary shell/Lua/JavaScript execution through the interface. Keep typed native commands narrowly scoped.
- No credentials in files. Future credentials must use macOS Keychain.
- No destructive or externally consequential execution without explicit target-specific approval.
- No unrelated system settings, permissions, directories, or files may be modified.
- Use a feature branch and an exclusive worktree for independent work. Never have two agents edit the same worktree. See CONTRIBUTING.md.
- Preserve earlier prototype files unless a scoped cleanup is requested; disconnected code is not a supported feature.
- Keep README.md and ARCHITECTURE.md truthful as functionality changes.
- Verify with `npm run build`, `cargo test --locked --manifest-path src-tauri/Cargo.toml`, and a native launch for UI/IPC changes.
- Cargo is configured offline and builds locally into `.build/target`; never follow or replace the legacy external target symlink.
