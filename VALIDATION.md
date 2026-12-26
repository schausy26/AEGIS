# Foundation validation — November 4, 2026

Environment: MacBook Air, Apple Silicon arm64, macOS 26.7.2, 16 GiB RAM. Existing Node/npm/Rust/Xcode Command Line Tools and cached dependencies were used. No installation or AI service connection was performed.

## Automated checks

- `npm run build`: TypeScript and Vite production build passed. Vite reports a non-blocking ~594 kB JavaScript chunk warning; split chart/module bundles in a later performance pass.
- `cargo test --locked --manifest-path src-tauri/Cargo.toml -- --nocapture`: 1 native collector test passed, 0 failures. It checks CPU warm-up rejection, nonempty CPU inventory, bounded CPU usage, valid memory capacity, and positive measurement interval.
- Observed test sample: 8 cores, 30.8% CPU, 12.54 / 16.00 GiB RAM, 196.4 / 228.3 GiB root filesystem usage, default interface en0. These are historical test observations, not fixed application values.
- `cargo fmt --manifest-path src-tauri/Cargo.toml -- --check`: passed.
- `git diff --check`: passed.
- `npm run tauri build -- --debug --bundles app`: native arm64 app bundle produced at `.build/target/debug/bundle/macos/AEGIS.app`.

## Native UI smoke check

Launched the built app through macOS, brought its window forward, and inspected its rendered interface and accessibility tree. Confirmed changing CPU/core/RAM readings, root filesystem usage, 100% charged battery on AC power, default-route throughput, populated network-interface rows, and growing performance history. Confirmed GPU/thermal sensor availability labels.

Cmd-K opens the palette; typing `network` and Return navigates to Network Intelligence. Density switching changes the control label and survives application restart. The first Option-number navigation test exposed macOS character translation; the handler now reads physical Digit key codes, and Option-3 / Option-1 navigation passed in the final native bundle. Panel swapping and restoration also passed.

This is a smoke check, not an exhaustive automated UI suite. Sensor failure injection, route-change injection, directory access, workflows, provider auth, and schedule execution are not validated features in this milestone. Earlier prototype service controls and file scanning are disconnected and are not exercised.

## Build notes

The initial Cargo attempt failed because the inherited target symlink points at unavailable external storage. A project-local Cargo configuration now builds offline in `.build/target` with four compilation jobs, leaving the symlink untouched and untracked. Build output consumed about 2 GiB during development. No release/notarized distribution was generated.
