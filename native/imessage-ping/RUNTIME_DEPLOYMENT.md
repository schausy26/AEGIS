# Protected iMessage runtime

Baseline commit: 819163a

## Deployment
- Dedicated AEGIS account, UID 502.
- Runtime directory: ~/Library/AEGIS Ping Runtime
- Directory permissions: 0700.
- Python and AppleScript permissions: 0600.
- Both source hashes verified against the baseline commit.
- Python launched in isolated mode.
- Existing replay ledger preserved.

## Verification
- 35/35 synthetic tests passed.
- Database and AppleScript diagnostics passed.
- Foreground reply received.
- Fast User Switching reply received.
- Reply received after listener restart.
- Single listener process confirmed.

## Remaining limitations
- No automatic startup.
- No automatic integrity verification at startup.
- No protection against same-account or administrator compromise.
- No AI or desktop-control integration.
- Unsupported Messages database interface.
- Sleep and reboot recovery remain unverified.
