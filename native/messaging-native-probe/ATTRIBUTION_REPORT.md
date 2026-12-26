# Native messaging attribution verification

Date: November 24, 2026
Source baseline: f78b35a

## Verified application identity

Bundle ID: com.aegis.messaging.attribution-probe.dev
Account: AEGISaegis
UID: 502
Observed PID: 36448
CDHash: 95e35435a2b9123b38c4c4283ff39c7b61db6423

## Results

- Synthetic probe tests passed.
- Application signature verified before and after deployment.
- Initial SQLite access failed with SQLITE_AUTH (23).
- User explicitly approved Full Disk Access for the native probe.
- Read-only schema metadata check passed after relaunch.
- TCC attributed access directly to the native application.
- TCC code requirement validation returned status 0.
- Full Disk Access authorization: Allowed (System Set).
- No message content was queried or replies sent.
- Previous unsuccessful LaunchAgent disabled and unloaded.

## Remaining limitations

- Ad hoc signing may require renewed permission after rebuilding.
- Full Disk Access is broader than the probe's functionality.
- Native message polling and reply submission are not implemented.
- Automatic startup remains unverified.
- AI and desktop control remain disconnected.
- SQLite busy timeout is not a hard operation deadline.

Preserve the existing authorized probe without rebuilding it in place.
