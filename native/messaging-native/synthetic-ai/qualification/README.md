# Phase 2.3 local GPT-OSS 20B qualification

December 11, 2026. The operator confirmed the Phase 2.2 UID 501 ↔ UID 502 fixture suites passed, including reciprocal identity, wrong UID and CDHash rejection, deadlines, concurrency, replay and socket cleanup. The [Phase 2.2 fixture handoff](../ipc/README.md) describes the transport and controls. Phase 2.3 completed one separately approved synthetic benchmark with the pinned local GPT-OSS 20B runner.

**December 11 checkpoint.** The operator confirmed the complete mock regression passed, including lifecycle, cancellation, deadlines, failure recovery, and fixture cleanup. The operator also confirmed full reboot recovery of Fixed Ping, normal memory pressure, zero swap, and 69% system-reported free memory after recovery. A later read-only check found Fixed Ping running as UID 502, PID 1701, with its expected signature and CDHash, zero swap, and 71% system-reported free memory. All three qualification signatures and CDHashes still match. There is no active model worker or Phase 2.3 job. The Ollama GUI is running separately.

**The 0.40.19 stage is archived evidence.** After reboot the installed Ollama version changed to 0.40.21. The historical stage's on-disk check against the app exits 1 with `PINNED_IDENTITY_REFUSED`. The new stage below targets a copy outside the app's update path.

## Historical 0.40.19 runner identity

| Evidence | Verified value |
| --- | --- |
| Prior arm64 requirement | `c7b085939ff43169b83da8b965a974a70787c51f` from the Ollama 0.40.16 checkpoint. The installed binary rejects this requirement. |
| Then-installed bundle | `/Applications/Ollama.app`, 0.40.19, arm64 app CDHash `fad57ef14973a40fdf4789e69619c346441b4b03`. Strict deep verification passed. |
| Runner | `/Applications/Ollama.app/Contents/Resources/llama-server`, signing identifier `ai.ollama.ollama`, Developer ID Infra Technologies Inc, Team ID `3MU9H2V9Y9`. Strict Apple anchor, team, identifier and arm64 CDHash requirement passed. |
| Selected arm64 CDHash | `ba68eb8db5d4c6a19bbe750127251c07700f8376` |
| Universal runner SHA-256 | `8a6952f18f530b4ea9e5c7e5d4f0df8dfd6b49adf1df0325f54d4c96079a5c58` |
| Installed GGUF blob | 13,793,422,816 bytes. Full read-only SHA-256 matched `8ecb5d4ad6172c63f9cbf1a07a04e525985a8a11a6e516da02b674c4010de716`. |

Ollama's 0.40.19 release updates `llama-server` from b12651 to b12734, consistent with executable version drift. The signed arm64 slice supports the host's minimum OS and has the expected local socket and key-file flags. This archived version did not execute a real Phase 2.3 benchmark. [Ollama release](https://github.com/ollama/ollama/releases/tag/v0.40.19) · [Runner update](https://github.com/ollama/ollama/pull/19917/files) · [Runner protocol and timings](https://github.com/ggml-org/llama.cpp/blob/b12734/tools/server/README.md)

The new runner pin is scoped to this harness. Before execution the server and guardian check the fixed vendor requirement on disk. The backend also authenticates the actual running model peer using the kernel audit token, UID, expected PID, exact arm64 CDHash, and expected job process group. The server and client authenticate one another by UID and exact CDHash before reading application frames. The guardian and admission logic are derived from `550369c1ef8a9eb9019cc413fe94cc0efaecc74e`. The model uses `--offline`, a private Unix socket, and a per-run bearer key passed through stdin. The harness has no cloud API client, paid API calls, Messages access, or desktop control.

## Archived 0.40.19 stage

`/Users/Shared/AEGIS-phase23.tBr1rhOu`, owned by UID 501, mode `0700`. The stage grants UID 502 search. The server grants UID 502 `read,readextattr` for dynamic verification. The client grants UID 502 `read,execute,readextattr`. The guardian, launchd plist, and metadata log are private to UID 501. The listener verifies mode `0600` and grants UID 502 socket write access for connect. No TCC grants are required for these fixtures.

| Executable | Signing identifier | CDHash |
| --- | --- | --- |
| `server` | `com.aegis.phase23.server` | `6f1e18fdda802fd1f021cbb46d1549a625e454f8` |
| `client` | `com.aegis.phase23.client` | `2f0ae12d213155fa8a10e03c3507090fd82f9928` |
| `guardian` | `com.aegis.phase23.guardian` | `6df0c1038ab4b9c8da43b1d2fb4155c2595a7bf5` |

The archived stage is separate from the deployed application. Its plist passed `plutil -lint`. The exact job is unregistered. Its artifacts and receipt remain intact.

## Recommended version-pinned runtime

The installed Ollama 0.40.21 bundle passed strict deep signature verification. Its timestamped hardened runtime `llama-server` passed the strict Apple-anchor requirement for Developer ID Infra Technologies Inc, Team ID `3MU9H2V9Y9`, identifier `ai.ollama.ollama`, and arm64 CDHash `0f82e45f0ac6b8798d72d05be69e09580b0ead22`. The universal file's observed SHA-256 is `6b4a17e267855495cfe0f5c0eda326961860e7078a8086b58c106059c2911b21`. Ollama 0.40.21 identifies the upstream runner source as llama.cpp b12973. The vendor's build script packages and signs the universal runner separately. [Ollama 0.40.21 release](https://github.com/ollama/ollama/releases/tag/v0.40.21) · [Runner source version](https://github.com/ollama/ollama/pull/20145/files) · [macOS packaging and signing](https://github.com/ollama/ollama/blob/v0.40.21/scripts/build_darwin.sh)

The arm64 slice targets macOS 14.0 or later. Its direct load commands reference only macOS system libraries and frameworks, including Accelerate, Metal, and MetalKit. The adjacent ggml, libllama, libmtmd, and server implementation files examined in the app bundle are x86_64. The arm64 executable contains the CPU and Metal backend registration symbols and embedded Metal library references. It also has an `@loader_path` runpath and supports runtime loading. The ggml source searches the executable and working directories for optional backends and honors `GGML_BACKEND_PATH`. A private runtime should start from a known clean working directory with the existing allowlisted child environment, excluding loader and backend overrides. Review any needed arm64 sidecar separately for path, architecture, provenance, signature, and digest before adding it. Include loaded-image verification in the supervised qualification. Treat unexpected non-system code or unavailable verification as incomplete qualification. [ggml loader source](https://github.com/ggml-org/llama.cpp/blob/b12973/ggml/src/ggml-backend-reg.cpp)

Use a byte-for-byte copy of the vendor-signed 0.40.21 runner in a new UID 501–private version directory, such as `~/Library/Application Support/AEGIS/Inference Runtimes/ollama-0.40.21-llama-b12973/`. Preserve the signature and macOS security metadata and allow neither symlinks nor group or other writes in the version directory. Keep the runner and license manifest together. The measured runner is 21,939,744 bytes (20.9 MiB). Two similarly sized versions would require about 42 MiB plus notices, receipts, and the small signed test stage. The existing 13,793,422,816-byte GGUF stays at its verified path. A full installed app snapshot would occupy about 708 MiB and include the updater and unrelated runtime components.

Ollama and llama.cpp are MIT-licensed. Preserve the supplied copyright and third-party notices, including `LLAMA_CPP_LICENSE` and `LLAMA_CPP_VENDORS_LICENSE`, plus applicable bundled component notices such as the Metal C++ notice. GPT-OSS 20B uses Apache 2.0 and its accompanying usage terms. Retain the model provenance and license reference with the existing blob. [Ollama license](https://github.com/ollama/ollama/blob/v0.40.21/LICENSE) · [llama.cpp license](https://github.com/ggml-org/llama.cpp/blob/b12973/LICENSE) · [GPT-OSS 20B model card](https://huggingface.co/openai/gpt-oss-20b)

The versioned protocol specifies a Unix `.sock` host, `--offline`, `--api-key-file`, the health and native completion endpoints, and timing fields. The real synthetic benchmark exercised authenticated health, missing- and wrong-key rejection, response parsing, and generation timings with the installed GGUF. The mock remains a test of the surrounding harness behavior. [b12973 server protocol](https://github.com/ggml-org/llama.cpp/blob/b12973/tools/server/README.md)

### Upgrade and rollback

1. With approval, stage the exact candidate in a new private version directory. Record the source release and upstream revision, runner SHA-256, signature requirement, native CDHash, dependency inventory, and model digest. Verify the source and copy before and after copying. If the installed source drifts during staging, stop and identify that version separately.
2. Point a new signed harness stage at the literal private path and the exact runner hash. Keep the guardian, reciprocal client/backend pins, model admission, and audit-token checks. Reverify signature and path before exec and validate the running model peer against its expected UID, PID, CDHash, and process group. Verify the previous or altered pin is refused. Use the existing signed mock suite for changes affecting harness behavior.
3. With separate execution approval, run one temporary supervised cross-account test with the existing GGUF and fixed prompts. Measure readiness, cold and warm generation, throughput, physical footprint, and cleanup. Verify the dependency and local-socket observations before promoting the new stage.
4. Keep the last qualified version and its signed stage beside the replacement. Promote or roll back by explicitly selecting a matching reviewed pair of runtime and stage. Never overwrite a version in place or select an unqualified build automatically. Deployment stays approval-gated. The current benchmark advances the pinned runtime only through synthetic functional qualification.

## Staged 0.40.21 runtime and signed candidate

Staging approved and completed December 11, 2026. The runner is at
`/Users/exampleuser/Library/Application Support/AEGIS/Inference Runtimes/ollama-0.40.21-llama-b12973/llama-server`.
The version directory and its AEGIS parents are UID 501-owned, mode `0700`, without shared ACLs. The runner is `0500` with one link, the license directory is `0500`, and copied notices are `0400`. Source and copy passed the strict arm64 vendor requirement and the recorded SHA-256 before/after verification. A byte comparison passed after copying. The old 0.40.19 CDHash requirement returned a requirement failure for the new copy. The backend and guardian recheck the exact native CDHash requirement, whole-file digest, and private runtime layout. The existing GGUF was reused at its fixed path.

The guardian enters the newly created empty `0700` request directory using a checked directory descriptor immediately before model exec and supplies only `HOME` and a fixed `PATH` via `execve`. Optional plugins cannot come from the app’s resource tree, inherited working directory, or inherited loader and backend variables. The executable directory permits only the pinned runner and the separate notices directory. This is a launch environment restriction. The real benchmark still needs a loaded-image and network-socket check.

| Executable in `/Users/Shared/AEGIS-phase23.DkkXKm6W` | Signing identifier | arm64 CDHash |
| --- | --- | --- |
| `server` | `com.aegis.phase23.server` | `241009b1a6ad90f82ad86173a325b4b800233d79` |
| `client` | `com.aegis.phase23.client` | `4f8105aabd8c7b47cd595e551edb062608cef5d3` |
| `guardian` | `com.aegis.phase23.guardian` | `ca7eb714a0b06c50bb447adcf181a85d63554865` |

The stage and executables are mode `0700`. UID 502 has search on the stage, `read,readextattr` on the server for dynamic signature verification, and `read,execute,readextattr` on the client. The guardian and supervision directory have no shared ACL. The client embeds the server CDHash, the plist supplies the client CDHash, and the backend embeds the guardian CDHash. The plist is `/Users/Shared/AEGIS-phase23.DkkXKm6W/supervision/com.aegis.phase23.DkkXKm6W.plist`. It passed lint and remains unregistered. No privacy grant is needed.

The signed synthetic run passed mutual IPC, fake PING while a request was pending, startup and generation deadlines, cancellation during startup and generation, model and guardian failure handling, and cleanup. Its model double checks the working directory is empty and rejects inherited test values for `GGML_BACKEND_PATH` and `LLAMA_ARG_HOST`. The candidate's offline disk check, strict signatures, plist pins, and ACLs passed. Frontend build passed with the existing bundle-size warning and offline Cargo tests passed 19 of 19.

## Consolidated benchmark record and operating procedure

**December 11 registration attempt.** UID 501 preflight passed with normal memory pressure, 69% system-reported free memory, zero swap, matching signed artifacts and runner pins, and a clean runtime. Temporary registration succeeded. The operator-side monitor tried to inspect the published activation socket immediately after bootstrap and found it absent. launchd recorded the job as pending activation. The monitor stopped before kickstart and booted out the exact job. The backend log stayed empty. The job, processes, sockets, and model runtime directories were absent after teardown. Fixed Ping remained active as PID 1701 under UID 502. No UID 502 request or model measurement occurred. Any authorized future attempt must check the plist before start and inspect the actual activation and IPC sockets after backend readiness, as described below. Backend activation validation stays in place.

**Corrected startup attempt.** The exact job reached `READY` once as PID 6571. The backend confirmed activation and the runner pin. The post-readiness monitor verified UID 501, PPID 1, PGID 6571, and UID 501/mode `0600` for both live Unix sockets. The independent ACL check aborted because it used one sorted `ls` listing and read the wrong line. A disposable pair of mode-`0600` Unix sockets reproduced the ordering and passed the per-path ACL checks. The monitor booted out the exact job and removed the two inode-matched residual sockets after confirming no workers remained. Fixed Ping PID 1701 remained active. The UID 502 client was held and the model never started. Preserve the accumulated startup log and distinguish new readiness lines from this attempt before any separately approved startup.

The [readiness observer](observe.py) now checks each socket independently and scopes readiness to new, complete log lines. [Disposable tests](test-readiness.py) on UID 501 passed with actual Unix sockets and native process metadata. They cover reversed listing order, missing and extra ACLs, incorrect owner or mode, a symlink, wrong process UID, parent, executable, and group, delayed readiness, stale and partial lines, deadline exhaustion, and one-run parsing. Fixture sockets and processes were removed. The test command is `/usr/bin/python3 -B native/messaging-native/synthetic-ai/qualification/test-readiness.py`. The observer's actual-run entry point requires approval for the exact signed stage.

**Consolidated run.** UID 501 preflight passed with normal memory pressure, 67% system-reported free memory, zero swap, the exact staged plist and signatures, and a clean runtime. The observer verified the single start, UID 501, PPID 1, and PGID 7479, plus mode `0600` and the expected individual ACLs on both sockets. The UID 502 client authenticated and ran one batch. The guardian (PID 7772) and pinned model (PID 7774) shared PGID 7479. The backend reported confirmed cleanup before returning its response and removed the application IPC socket. Registration, processes, sockets, and runtime directories were absent after teardown. The observer removed the inode-matched residual activation socket after bootout. Fixed Ping PID 1701 remained active. System-wide swap in use was 1,951.5 MiB at the post-run check.

The loaded-file sample showed the pinned private executable, existing GGUF, Apple system components and Metal resources. The arm64 runner's strict vendor pin was reverified. Its Mach-O direct dependencies are all macOS libraries and frameworks, including Accelerate, Metal and MetalKit. No Ollama.app library or external ggml plugin appeared in the live sample. The observer returned `REVIEW_REQUIRED` because `lsof -d txt` groups code and data and its allowlist also saw OS analytics, logging, ICU, and Metal cache mappings. The reviewed sample supports the expected dependency layout. It cannot certify an exhaustive loaded-image history or assign executable protection to each mapping after the process exits. The dependency observer status is preserved separately from the passing server and client suites.

The operator reported the UID 502 client suite passed, including authentication, synthetic PING, and temporary replay cleanup. Four authenticated runner descriptor samples showed no IP sockets. The server independently confirmed request authentication, model cleanup before reply, and IPC socket removal. A later check found the exact job absent again, no benchmark process, socket, or runtime directory, and the production Fixed Ping signature and CDHash `18ab3e0063c642b7a02989b93c4329cbe004cc9e` unchanged at UID 502, PID 1701.

| Measurement | Result |
| --- | ---: |
| New-process cold readiness | 13,430 ms |
| Completion 1 | 534 ms, 77.07 tokens/s |
| Warm completion 2 | 676 ms, 61 tokens/s |
| Warm completion 3 | 689 ms, 60 tokens/s |
| Runner kernel footprint high-water mark | 271,329,912 bytes (258.8 MiB) |

The job shown below has completed and been deregistered. Keep its signed artifacts and log as evidence. A future run requires separate approval and a fresh, matched signed stage.

**UID 501, preflight.** Verify the three staged CDHashes against the table and require the on-disk runner check to pass. The last three commands should yield no worker, unfinished runtime directory, or staged socket. Have UID 502 ready before continuing.

```sh
stage=/Users/Shared/AEGIS-phase23.DkkXKm6W
for part in server client guardian; do
  /usr/bin/codesign --verify --strict "$stage/$part" || break
  /usr/bin/codesign -dv --verbose=4 "$stage/$part" 2>&1 | /usr/bin/grep '^CDHash='
done
"$stage/server" --check-runner
/bin/ps -axo pid=,uid=,comm= | /usr/bin/awk '/\/(llama-server|model-fixture)$/ || /AEGIS-phase23\.DkkXKm6W\//'
/usr/bin/find /private/tmp -maxdepth 1 -user 501 -type d -name 'aegis-model-probe.*' -print
/usr/bin/find "$stage" -maxdepth 2 -type s -print
```

**UID 501, one temporary registration.** Record the existing log boundary before startup and inspect only the new startup lines. Start once without `-k`. Wait for `containment_and_runner_pin result=PASS` and `listen result=READY` in the private log. Confirm the printed PID belongs to UID 501, has PPID 1 and has PGID equal to its PID. Both sockets must be owned by UID 501 with mode `0600`. Inspect each path separately for ACLs. The activation socket has no shared ACL. The IPC socket grants UID 502 only `write` to connect. The server validates the activation descriptor through the published-path challenge.

```sh
/bin/launchctl bootstrap gui/501 /Users/Shared/AEGIS-phase23.DkkXKm6W/supervision/com.aegis.phase23.DkkXKm6W.plist
backend_pid=$(/bin/launchctl kickstart -p gui/501/com.aegis.phase23.DkkXKm6W)
/bin/ps -p "$backend_pid" -o pid=,uid=,ppid=,pgid=,comm=
/usr/bin/grep '^phase23 ' /Users/Shared/AEGIS-phase23.DkkXKm6W/supervision/qualification.log
/usr/bin/stat -f 'uid=%u mode=%Lp type=%HT' /Users/Shared/AEGIS-phase23.DkkXKm6W/supervision/activate.sock
/usr/bin/stat -f 'uid=%u mode=%Lp type=%HT' /Users/Shared/AEGIS-phase23.DkkXKm6W/ipc.sock
/bin/ls -lde /Users/Shared/AEGIS-phase23.DkkXKm6W/supervision/activate.sock
/bin/ls -lde /Users/Shared/AEGIS-phase23.DkkXKm6W/ipc.sock
```

**UID 501, start the dependency observation in a separate Terminal before switching accounts.** It waits for the authenticated model PID in the private log and reads the mapped executable and library paths while that process is alive. The expected executable is the private runner. Expected libraries are macOS system components, including the dyld shared cache. Review any other executable mapping before crediting the dependency check. A missed sample leaves the loaded-image check incomplete.

```sh
/bin/sh <<'PHASE23_IMAGES'
log=/Users/Shared/AEGIS-phase23.DkkXKm6W/supervision/qualification.log
runner='/Users/exampleuser/Library/Application Support/AEGIS/Inference Runtimes/ollama-0.40.21-llama-b12973/llama-server'
remaining=215
while [ "$remaining" -gt 0 ]; do
  model_pid=$(/usr/bin/awk '$1=="phase23" && $2=="stage=authenticated_model_ready" && $3~/^pid=[0-9]+$/ {sub(/^pid=/,"",$3); print $3; exit}' "$log")
  if [ -n "$model_pid" ]; then
    [ "$(/bin/ps -p "$model_pid" -o comm=)" = "$runner" ] || exit 1
    /bin/ps -p "$model_pid" -o pid=,uid=,ppid=,pgid=,comm=
    /usr/sbin/lsof -nP -a -p "$model_pid" -d txt -Fn
    exit $?
  fi
  /bin/sleep 1
  remaining=$((remaining - 1))
done
exit 1
PHASE23_IMAGES
```

**UID 502, within 120 seconds of readiness.** Run the client once. It submits the fixed authenticated request that starts the model.

```sh
/Users/Shared/AEGIS-phase23.DkkXKm6W/client
```

Require mutual authentication, synthetic PING and replay cleanup, one cold readiness measurement, three completion records with generation rates, four successful no-IP-socket snapshots, peak physical footprint, and confirmed cleanup before response. A failure, missing metric, unexpected process, or cleanup uncertainty ends the run. Do not retry the single-use stage.

**UID 501, on either outcome.** Remove the exact temporary job and verify teardown.

```sh
/bin/launchctl bootout gui/501/com.aegis.phase23.DkkXKm6W
/bin/launchctl print gui/501/com.aegis.phase23.DkkXKm6W
/usr/bin/find /Users/Shared/AEGIS-phase23.DkkXKm6W -maxdepth 2 -type s -print
/usr/bin/find /private/tmp -maxdepth 1 -user 501 -type d -name 'aegis-model-probe.*' -print
/bin/ps -axo pid=,uid=,comm= | /usr/bin/awk '/\/(llama-server|model-fixture)$/ || /AEGIS-phase23\.DkkXKm6W\//'
```

`print` should report no such service. The last three commands should yield no rows. If an artifact or process remains, capture metadata for that exact object and stop for review. Keep Fixed Ping running independently.

## Measurement limits and provisional deadlines

The run used one new runner and three sequential completions, with a 1,024-token context, a 96-token output cap, one slot, and prompt caching and automatic warmup disabled. Cold readiness measures monotonic time from guardian launch to the authenticated healthy response. Filesystem caches were left in their normal state. Completion latency is wall time. Generation speed uses the runner's reported generation token count and duration. Descriptor snapshots cover four moments and provide no continuous network audit.

`ModelSample.c` reads `proc_pid_rusage(RUSAGE_INFO_V4).ri_lifetime_max_phys_footprint` for the authenticated runner PID and keeps the highest returned value at readiness and each completion. This is the macOS process footprint ledger maximum up to the last sample. The installed SDK exposes resident size separately. The ledger includes task-charged categories such as compressed private memory and certain IOKit allocations, while clean file-backed and shared mappings can contribute to residency without a matching charge. The run did not measure resident GGUF pages, per-device Metal allocations, the guardian and other processes, or system-wide peak use. The 13,793,422,816-byte GGUF size describes disk storage. System swap rising from zero to 1,951.5 MiB after the run is a system-wide observation. It cannot be attributed in full to the model. Keep future memory evidence in separate process-ledger, mapped/resident, Metal and system categories rather than adding overlapping readings. [XNU task accounting](https://github.com/apple-oss-distributions/xnu/blob/main/osfmk/kern/task.c) · [Apple Metal memory analysis](https://developer.apple.com/documentation/xcode/analyzing-the-memory-usage-of-your-metal-app)

Keep the signed benchmark's 90-second startup, 45-second per-completion, 180-second batch and 185-second caller limits intact. For the next single-request synthetic development trial, use this provisional budget before enabling any integration.

| Phase | Budget | Basis |
| --- | ---: | --- |
| Admission and authentication | 3 s | Budget for IPC and peer checks before model work. |
| Cold startup | 25 s | 13.43 s × 1.5 gives 20.15 s. Round up with extra contention headroom. |
| One completion | 5 s | The slowest sample was 0.689 s. Its two-second margin is 2.689 s, rounded up further for a bounded longer prompt. |
| Confirmed model cleanup | 8 s | Preserve the tested guardian and recovery allowance. |
| IPC response | 2 s | Preserve a delivery allowance after cleanup. |
| Caller completion deadline | 45 s | 43 s for the above phases and 2 s of caller margin. |

Use one monotonic absolute deadline and cap each phase by the time remaining before cleanup and response reserves. Synchronous Security.framework calls still require an external deadline boundary if a hard wall-clock guarantee is needed. One short batch cannot establish tail latency or longer-context performance. Calibrate the provisional limits with bounded synthetic context and maximum output before considering live use. The [Phase 2.4 plan](PHASE_2_4.md) defines that scope.
