# Experimental cross-user battery IPC

This isolated command-line test is not a service, messaging integration, or desktop-control bridge. It accepts exactly `BATTERY/1` and returns a real battery percentage using a fixed `/usr/bin/pmset -g batt` invocation. No arbitrary program, argument, or GUI action can be requested. It does not read or send messages, access models, or write to the application database.

Both endpoints use `getpeereid` to verify the other endpoint's non-root macOS user ID before exchanging data. Requests and responses are bounded and have deadlines. The one-shot server refuses a root or same-user peer, checks that the socket's parent is a directory owned by the server user and not writable by other users, never replaces an existing socket path, and times out. A test directory may be traversable and its socket connectable by other local users; rejected connections can deny service. The server tests account identity, not process identity: **any process running as the authorized account can issue the battery request**. This is not an adequate trust boundary for desktop control or messaging. Never expose consequential actions through this prototype.

Build and test locally with the installed Rust compiler:

```sh
mkdir -p .build/cross-user
rustc --edition=2024 --test native/cross-user/battery_ipc.rs -o .build/cross-user/battery-ipc-tests
.build/cross-user/battery-ipc-tests
rustc --edition=2024 native/cross-user/battery_ipc.rs -o .build/cross-user/battery-ipc
```

For a manual two-user test only, the personal user creates a fresh owner-controlled temporary directory in `/Users/Shared`, grants traversal, and starts `battery-ipc server SOCKET AEGIS_UID`; the AEGIS user runs `battery-ipc client SOCKET PERSONAL_UID`. The server times out after three minutes. Remove only the test's own socket and directory afterward. Do not install it as a LaunchAgent. Cross-user account credentials must not be entered into AEGIS or a test script.

On November 14, 2026, the personal account (UID 501) ran the one-shot listener and the AEGIS account (UID 502) ran the client. The listener exited successfully and the user confirmed that the client printed a battery percentage. The temporary socket and directory were removed. This is one successful manual test, not proof that unrelated processes under either account cannot impersonate the intended application.

A separate personal-session computer-use fixture test, using the existing model-free loopback stub, failed on its first attempt and succeeded on the second. The fixture pressed and verified its own button. This was not initiated over the cross-user IPC and did not use an AI model. The existing fixture's intermittent observation failure remains unresolved.

Before any future control capability, the design needs independent review, a strong application identity in addition to user IDs, authenticated and allowlisted iMessage senders, target-specific backend authorization and native approval, replay protection, session/console-user checks, a durable audit policy, rate limits, and failure-safe cancellation. Fast User Switching and Messages activation behavior must be verified on the actual system. The local model server's existing lack of authentication remains a separate risk. No messaging, AI inference, launchd installation, or accessibility action is implemented here.
