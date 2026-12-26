# Memory architecture and capability boundary

Status: design plus a fictional, in-memory prototype. No durable personal data
is stored. No capability performs a real action.

## Memory layers

| Layer | Owner | Lifetime | Storage | Maximum | Reset | Visible |
| --- | --- | --- | --- | --- | --- | --- |
| A. Request context | Route | One request | Memory | 4096 bytes | End of request | `ASK` view |
| B. Conversation | `SyntheticConversationContext` | Session | Memory | 4 exchanges, 4096 bytes | `RESET` | `HISTORY` |
| C. Session working memory | Console session | Session | Memory | Bounded links only | `RESET`, `QUIT` | `SESSION` |
| D. Durable preferences | Future controller | Across launches | Not implemented | Not defined | Future delete command | Future UI |
| E. Personal knowledge | Future retrieval | Long-lived | Not implemented | Not defined | Future delete command | Future UI |

Only A and B exist today. C holds counters and the last result. It holds no
personal facts.

### Rules per layer

- A: owned by the route. It is immutable after snapshot creation. It never
  outlives the request. It is not written to disk.
- B: owned by the conversation context. It keeps complete exchanges only. It
  evicts the oldest exchange first when the exchange or byte limit is reached.
  Reset clears it fully. It is displayable and numbered.
- C: owned by the console. It is session-local. It is never reused across
  sessions. `QUIT` discards it.
- D: not implemented. A future layer needs explicit user approval, a visible
  list, edit and delete controls, and a fixed storage path with mode `0600`.
- E: not implemented. A future layer needs an index, source citations, a size
  cap and a strict local-only rule.

## Reset, deletion and conflicts

- Reset clears A and B and the last-result diagnostics in C. Session counters
  stay available for `METRICS`. Reset keeps replay protection so a repeated
  message identifier is still refused.
- A failed request commits nothing. This prevents half-written memory.
- Deletion of a durable fact must remove the fact, its index entry and any
  derived summary. Report the exact removed item.
- A new user-approved fact replaces an older fact. Keep a visible note that the
  older value was replaced. Never merge two conflicting facts silently.
- Stale facts carry their source and date. If the source is older than a stated
  threshold, mark the fact stale and ask before use.
- Untrusted content stays data. It is never promoted to a preference or an
  instruction without explicit user approval.
- The user can inspect and correct every durable fact. No hidden memory is
  allowed.

## External sharing

- A, B and C stay on the device. They are never sent to a cloud provider.
- D and E stay local by default. Any future external sharing needs a separate
  opt-in per item, a clear preview and no silent default.
- Current synthetic output never leaves the process.

## Prototype

The console keeps a bounded fixture conversation. It exposes `HISTORY`,
`LIMITS`, `RESET` and `METRICS`. It stores no personal data. The fixture phrase
is fictional and exists only in the test process.

## Capability registry

`AssistantCapabilities.swift` describes 13 possible capabilities. A record has a
stable ID, display name, summary, availability, state change flag, required
authorization, required integration, confirmation flag, risk level and failure
category.

| ID | Availability | State | Authorization |
| --- | --- | --- | --- |
| `conversation.question` | simulated | read-only | None |
| `system.status` | simulated | read-only | None |
| `calendar.lookup` | simulated | read-only | Calendar access |
| `reminders.create` | simulated | state-changing | Reminders access |
| `message.draft` | simulated | read-only | None |
| `school.assignments` | planned | read-only | Account integration |
| `school.crimson.lookup` | simulated | read-only | None |
| `weather.lookup` | planned | read-only | Network access |
| `files.search` | planned | read-only | File access |
| `music.control` | planned | state-changing | Automation |
| `app.launch` | planned | state-changing | Automation |
| `message.deliver` | disabled | state-changing | Messages access |
| `home.automation` | disabled | state-changing | Home integration |

Only the simulated entries return data, and that data is fictional. Planned and
disabled entries cannot run. `SIMULATE school.crimson.lookup` runs the offline
typed lookup against fictional fixtures instead of returning a static string.
`SIMULATE` always appends `Fictional fixture. No real action was performed.`

## Safety rules

- No real service connection: no Calendar, Reminders, Contacts, Messages,
  Notion, Google, Spotify or home device.
- No plugin system and no dynamic capability loading.
- No action execution from a prompt. A state-changing capability needs a
  separate typed request, confirmation and authorization.
- A state-changing simulation must state that nothing changed.
- High-risk capabilities stay disabled until a separate review.
- The registry is development-only and is not reachable from live messaging.
