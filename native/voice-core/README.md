# AEGIS voice core (standalone, offline)

Offline voice assistant core for AEGIS. It runs fully on this Mac. It uses no
network, no paid API, no subscription, no model download, no Ollama, and no
external drive. It does not touch `native/schoology/`, the Tauri app, or any
installed service. It is not connected to the running AEGIS app.

## What it provides

- **Continuous conversational context:** after the wake phrase, requests work
  without repeating it. Follow-ups such as "again", "what about tomorrow", or a
  short pronoun request reuse the last intent. The session returns to idle after
  an inactivity timeout (default 45 seconds).
- **Natural voice responses:** `SystemSpeechOutput` runs the installed
  `/usr/bin/say` command. Text goes over stdin (`-f -`); user text never becomes
  a command argument and no shell runs. Only installed system voices are used; no
  voice is downloaded.
- **Interruptible speech:** saying the wake phrase while AEGIS speaks stops the
  current utterance and handles the new request. `stop()` stops playback at once.
- **Wake phrase detection:** "Hey AEGIS" is detected in partial transcripts,
  including case, punctuation, and one-letter spelling variants of "AEGIS".
- **Real-time partial transcript processing:** constant phrase matches (time,
  date, status, help, history, greetings) act on the first confident partial.
  Lower-confidence text waits for a stable repeat or the final transcript.
  Repeated or growing partials of a handled request are not answered twice.
- **Intent recognition and confidence scoring:** rule-based intents with a score
  from 0 to 1 and a 0.7 threshold. Low-confidence input gets an explicit
  clarification instead of a guessed answer.
- **Conversation history in memory:** bounded role/text/intent/confidence/time
  turns with `clearHistory()`. Nothing is written to disk.
- **Low-power idle mode:** starts in idle. In idle, transcript input is ignored
  (only a string scan for the wake phrase runs), the idle timeout does not tick,
  and no speech is produced.
- **Immediate stop and cancellation:** say "stop", "cancel", "never mind",
  "quiet", or call `stop()`. Speech stops at once, pending input is discarded,
  the session enters idle, and no confirmation is spoken.

## Build and test

```sh
bash native/voice-core/build.sh
```

This compiles and runs the isolated tests, then builds
`.build/voice-core/aegis-voice-core`. The tests use a manual speech output and an
injected clock. They do not use a microphone, an audio device, or the network.

Manual check without audio:

```sh
printf 'partial hey aegis\nfinal hey aegis\nfinal what time is it\nfinal stop\nquit\n' \
  | .build/voice-core/aegis-voice-core --silent
```

Manual check with speech (uses `/usr/bin/say`):

```sh
.build/voice-core/aegis-voice-core
```

Harness lines: `partial <text>`, `final <text>`, `tick <seconds>`, `stop`,
`sleep`, `history`, `quit`.

## Integration instructions

`VoiceAssistant` is a synchronous class. Call it on one thread (normally the main
thread). It does not open a microphone; an audio adapter supplies transcript
text.

1. Build an audio/recognition adapter. The existing opt-in `SpeechAnalyzer`
   pattern in `native/schoology/voice/Voice.swift` shows how to get progressive
   English partial text and final segments. Do not reuse or edit that folder from
   this module.
2. Forward each progressive update to `receivePartial(text)` with the current
   utterance text (committed text plus volatile text). Forward each completed
   segment to `receiveFinal(text)`.
3. Choose a `SpeechOutput`:
   - `SystemSpeechOutput` for the installed macOS `say` command.
   - `SilentSpeechOutput` for tests or a text-only view.
4. Show `mode` (`idle`, `listening`, `speaking`), `isLowPower`, `lastIntent`,
   `lastResponse`, and the last turns from `history`. Label `idle` as low-power
   and do not show a response before `onResponse` fires.
5. Call `tick()` from a UI timer (about once per second) only while the mode is
   not idle, so the conversation can time out to low power.
6. Wire a visible Stop button to `stop()`.

Minimal use:

```swift
let assistant = VoiceAssistant(speech: SystemSpeechOutput())
assistant.onResponse = { text in /* show and log */ }
assistant.onModeChange = { mode in /* update status */ }

assistant.receivePartial("hey aegis what time is it") // wakes and answers
assistant.receiveFinal("hey aegis what time is it")   // deduplicated
assistant.receiveFinal("what is the date")            // follow-up, no wake phrase
assistant.receivePartial("stop")                      // immediate stop, idle
```

### Wiring into the Tauri app (future, separate change)

This module is not compiled into AEGIS and no Tauri command calls it. To connect
it later behind the AEGIS security boundary:

- Keep microphone capture and speech recognition opt-in in a standalone signed
  native helper, as with the existing Voice preview. Do not add a general shell,
  JavaScript, or Lua execution path.
- If a Tauri command is added, make it a narrow typed command with fixed
  operations (for example: start session, stop, sleep, status, recent turns). No
  command may accept an executable, argument, path, or free-form question for a
  model.
- Keep all state in memory; do not persist audio, transcripts, or credentials.
- Update `README.md` and `ARCHITECTURE.md` when the module becomes connected.

## Limits

- Intent recognition is deterministic and covers local time, date, status,
  help, history, greetings, sleep, and stop. It does not answer general
  knowledge questions and does not call a language model.
- Speech uses the default installed system voice. Voice selection and language
  switching are not implemented.
- `SystemSpeechOutput.stop()` cancels the process and does not report normal
  completion. Callers update state through `VoiceAssistant`.
- Wake phrase detection needs the phrase to appear in transcript text. A
  separate always-on detector is not included.
