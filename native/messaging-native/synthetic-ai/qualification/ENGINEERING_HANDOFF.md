# AEGIS engineering handoff: Phase 2.6

## State

- Checkout: `/Users/exampleuser/Projects/AEGIS/aegis-command-center/.build/freebuff-aegis`
- Branch: `freebuff/phase25-review`
- Phase: 2.6, developer console and offline reliability
- Live deployment: blocked. Simulation is not deployment evidence.

## Architecture map

| Area | Files |
| --- | --- |
| Route and policy | `synthetic-ai/SyntheticMessagingRoute.swift` |
| Bounded context | `synthetic-ai/SyntheticConversationContext.swift` |
| Replay and fixtures | `synthetic-ai/SyntheticReplayFixture.swift` |
| Console | `qualification/OfflineConversationSimulator.swift` |
| Providers | `qualification/ConversationProviders.swift` |
| Capabilities | `qualification/AssistantCapabilities.swift` |
| Scenarios | `qualification/ConsoleScenarios.swift` |
| Parser | `qualification/pilot-diagnostics.py` |
| Readiness | `qualification/pilot-readiness.py` |
| Dashboard | `qualification/pilot-dashboard.py` |
| Orchestrator | `qualification/pilot-offline.py`, `pilot-offline.sh` |
| Tests | `qualification/test-pilot-*.py`, `test-pilot-console.sh`, `synthetic-ai/test.sh` |
| Signed stage and deployment | `qualification/PHASE_2_5.md` (historical) |

The native messaging app, the signed pilot stage and the Codex integration
checkout are separate. Do not edit them from this branch.

## Verified in this phase

- Five ASKs show four committed exchanges.
- All reset aliases clear context and display state, send no reply, keep replay
  protection and leave the console usable.
- Late callbacks cannot commit after reset.
- 30 scenarios are defined. 17 runnable console scenarios pass.
- The console has the documented commands, typed providers, a capability
  registry and a clean ANSI/plain presentation.
- The parser rejects invalid UTF-8, oversized lines, bad numbers, bad pairings
  and unknown categories.
- Readiness separates static, simulation, regression suite and live levels.
- The orchestrator uses fresh run directories and keeps failed and skipped
  suites visible.
- The dashboard is static, escaped and has no network or path leakage.

## Unverified

- Real tokenizer output and real model generation.
- Messages delivery, sender validation in production, and the production lock.
- The new signed app and the UID 502 no-send preflight.
- A personal-mode app, supervisor and launchd stage.
- Long-run memory behavior under pressure.

## Commands

```sh
q=native/messaging-native/synthetic-ai/qualification

# Interactive console
sh "$q/pilot-console.sh"

# Scripted console
sh "$q/pilot-console.sh" --script FILE

# Quick offline checks
sh "$q/pilot-offline.sh" --quick

# Full offline suite and report
sh "$q/pilot-offline.sh" --full

# Regenerate the report from the latest run
sh "$q/pilot-offline.sh" --report-only

# Open the dashboard after a run
open .build/pilot-dashboard.html

# Parser and readiness directly
/usr/bin/python3 -B "$q/pilot-diagnostics.py" --strict .build/pilot-offline.log
/usr/bin/python3 -B "$q/pilot-readiness.py" --log .build/pilot-offline.log \
  --summary .build/pilot-summary.json --markdown .build/pilot-readiness.md
```

Artifacts: `.build/pilot-runs/run-<time>-<pid>/`, `.build/pilot-dashboard.html`,
`.build/pilot-readiness.md`, `.build/pilot-summary.json`, `.build/pilot-summary.md`.
`latest.txt` points to the current run.

## Roles

- **Freebuff** is the development agent. It edits code, runs tests and makes
  local commits. Its chat interface is not a model API.
- **Codex** is the integration and verification agent. It reviews commits,
  merges into its branch and repeats verification.
- **A future inference provider** is a local process behind a typed boundary. It
  is not an agent and has no tools.
- **The AEGIS app** is the product. It owns the UI, authorization and user data.

No role may silently gain another role's authority.

## Authorization boundaries

These need separate approval: model execution, model download, Messages access,
the secondary account, launchd registration, new signed stages, privacy
permissions, production deployment and external messages. This branch does none
of them.

## Blockers

- No approved signed stage for personal inference.
- No approved model execution for the personal mode.
- Signed-suite and parser scenarios cannot run inside the console by design.
- Real Messages delivery remains out of scope for this checkout.

## Next tasks

1. Review and integrate these commits.
2. Run the full offline suite on the integration branch.
3. Design the personal-mode signed stage and manual verification plan.
4. With separate approval, run one bounded personal-mode model test.
5. Add durable memory only after the memory design is approved.

## Codex review prompt

> Review branch `freebuff/phase25-review` from `15087f4` through the Phase 2.6
> commits. Confirm that committed history, reset aliases, late-callback
> suppression, provider errors, parser limits, readiness levels and the
> orchestrator status model match `PHASE_2_6.md`. Run
> `sh native/messaging-native/synthetic-ai/qualification/pilot-offline.sh --full`
> and confirm the signed log, summary and dashboard agree. Check that no suite
> treats SKIP or NOT RUN as PASS and that no exported HTML contains paths,
> prompts or replies. Do not start a model, access Messages, register a job or
> deploy. Report discrepancies with exact file and line references.
