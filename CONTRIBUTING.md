# Contributing with Claude Code and Codex

Read AGENTS.md before work. Use a feature branch and review changes before merging.

## Exclusive ownership

One agent owns one worktree at a time. Before editing, record the task, branch, worktree, and files/modules claimed in the shared chat or handoff. The lead coordinates integration. A Git branch alone does not isolate files: two agents must never share a working checkout. Stop and coordinate if a file claim overlaps.

Create an independent checkout from an agreed clean commit:

```sh
git worktree add ../aegis-network -b feat/network-diagnostics feat/verified-local-foundation
```

Run each worktree's tests independently. Do not install dependencies without user permission. A fresh worktree does not inherit node_modules. Do not run two dev servers on port 1420; launch only the checkout under review. Avoid editing shared lockfiles concurrently. Agree on one dependency owner.

## Handoff and integration

1. Make focused commits on a feature branch; never force push or reset another agent's work.
2. Supply the exact commit SHA, touched files, rationale, tests, and known limitations.
3. The lead reviews the diff, then merges/cherry-picks while no other agent edits the integration checkout.
4. Resolve conflicts deliberately with both owners. Do not silently choose one side.
5. Run the full milestone checks after integration. Leave a clean working tree.

No automatic messages, publication, deployment, destructive operations, dependency installation, or AI billing setup are part of a code contribution. Codex and Claude Code are development tools; consumer subscriptions are not assumed to supply app API access.

## Checks

```sh
npm run build
cargo fmt --manifest-path src-tauri/Cargo.toml -- --check
cargo test --locked --manifest-path src-tauri/Cargo.toml -- --nocapture
npm run tauri build -- --debug --bundles app
```

The native unit test reads this Mac's real counters. UI review must cover command palette, navigation, density persistence, unavailable sensor display, and graph sampling. Do not enable dormant lifecycle tests or launch external services to test this milestone.
