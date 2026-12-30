# Doppelganger — Build Notes

## Build 3 (v1.2, build 3) — code complete Dec 29, 2026; Codemagic PENDING (parent's browser route)

- **Scope: OpenRouter support** (Kita's order, Dec 29, 2026). Build 2
  had no API-key field and sent no Authorization header — the
  OpenRouter key he bought credits for ($5/month cap) had nowhere
  to go. Build 3 adds a second backend; PC (Ollama) mode is builds
  1–2 behavior, untouched, and stays the default.
- **Version:** all eight version values in `project.yml` bumped to
  1.2 / 3 (app target AND share-extension target: MARKETING_VERSION,
  CURRENT_PROJECT_VERSION, CFBundleShortVersionString,
  CFBundleVersion in each).
- **Design:**
  - `SettingsStore` gains `ChatProviderMode` (.pc / .openRouter,
    persisted), `openRouterModel` (default
    `anthropic/claude-haiku-5.5`, the exact string from the Dec 29
    setup checklist), `openRouterEndpoint` (default
    https://openrouter.ai/api/v1, editable), and
    `availableOpenRouterModels`. `activeModel` stamps chats with
    whoever answered. PC defaults are unchanged — the 4B stays the
    PC pick; the dormant-8B rule is untouched.
  - **Key:** new `Doppelganger/KeychainStore.swift` — Blind Sight's
    KeychainStore pattern verbatim in structure (generic-password
    items, service = own bundle id, AfterFirstUnlockThisDeviceOnly),
    account `openrouter.apiKey`. The key is read from the Keychain
    at the moment a request is made; it is never in UserDefaults,
    never in a published property. Added to the share extension's
    sources in project.yml because the extension compiles
    SettingsStore.swift (the extension itself stays PC-only).
  - **Client:** new `Doppelganger/OpenRouterClient.swift` —
    OpenAI-compatible: POST /v1/chat/completions with Bearer auth,
    SSE streaming parsed into the same token callback OllamaClient
    uses, plus a non-streaming `complete` for the summary/title
    housekeeping calls and `listModels` (GET /v1/models) for the
    picker. Photos ride as OpenAI image parts (data-URI JPEG,
    the same base64 the Ollama path sends); text-only messages
    stay plain content strings. Server error messages are parsed
    and surfaced; a 401 reads as "check the key in Settings."
  - **ChatStore** branches at exactly two choke points
    (`streamReply`, `completeReply`); the whole generation
    lifecycle — buffer, announcements, stop/regenerate, outbox,
    summarize, auto-title — is shared. The PC memory integration
    is NOT branched: the context pull at chat start, "Remember
    this," notes, and /chats sync run off the PC store in both
    modes, so OpenRouter chats remember and are remembered.
    Awake line in OpenRouter mode reports key presence instead of
    /api/ps; Wake/pre-warm are PC-only (Wake announces there is
    nothing to wake); failure speech and the outbox wording name
    OpenRouter when it is the one that failed.
  - **Settings UI:** a "Who answers" picker at the top (Your PC /
    OpenRouter) with a footer that says who is answering and that
    chats/memory stay on the PC either way; only the active mode's
    section is shown (PC addresses + PC model + context size, or
    the OpenRouter section). The OpenRouter section mirrors Blind
    Sight's key rows: status ("Saved in Keychain" / "Not entered"),
    SecureField, Save (announces, clears the field, fetches the
    model list), Remove when present; endpoint field; model picker
    fed by /v1/models with the current choice always present.
- **Files changed:** `project.yml`,
  `Doppelganger/SettingsStore.swift`, `Doppelganger/ChatStore.swift`,
  `Doppelganger/SettingsView.swift`; new
  `Doppelganger/KeychainStore.swift`,
  `Doppelganger/OpenRouterClient.swift`; plus these notes and the
  feature list.
- **Not verifiable from code (no key available in the build
  environment, none invented):** any live OpenRouter call — model
  list fetch, streaming shape against the real service, photo
  parts against Haiku, and the error text of a rejected key. First
  on-device pass should follow the Dec 29 checklist: canon test,
  missing-memory test, then check OpenRouter Activity (expected
  cost: cents).
- **Codemagic: PENDING — handed to the parent agent.** Parent step:
  Codemagic app `6b32a4c0def0a32a2104bb3d`, workflow
  `build-doppelganger-ipa`, branch `main`, HEAD commit (see the
  push line appended below once known) — trigger ONE build,
  download `Doppelganger.ipa`, verify bundle
  `com.kita.doppelganger` / version 1.2 (3) with the share
  extension present, save as `~/workspace/Doppelganger-build3.ipa`.

## Build 2 (v1.1, build 2) — code complete and pushed Dec 28, 2026

- **Scope: all 40 approved items** — features 1–18 from
  `~/workspace/mimic-chat/FEATURE-LIST.md` (Build 2 batch) plus all 22
  findings (6 bugs, 16 enhancements) from
  `DESIGN-ACCESSIBILITY-AUDIT.md`. Nothing triaged out.
- **Version:** all four fields in `project.yml` bumped to 1.1 / 2
  (app target AND the new share-extension target).
- **PC server change (audit finding 14):** memory-store `server.js`
  gained `GET /chats?summary=1` (id/title/model/messageCount/created/
  updated, no message bodies). Backup `server.js.bak-2026-12-28-pre-build2`
  beside the live file; deployed Dec 28, 20:15 CT by killing only the
  port-5035 `memory-store\server.js` process and restarting task
  MuseMemoryStore. Regression-verified: /health, /memories, /context,
  /notes, /product, full /chats, and a POST/GET/PUT/DELETE round-trip
  all pass; summaries carry no messages field. Staging copy:
  `server-work/server.js`; deploy script/log: `server-work/deploy-build2.ps1`,
  PC `deploy-build2.log`.
- **Key design facts:** the server drops unknown chat-level fields on
  POST/PUT /chats, so pins live client-side (UserDefaults) and the
  rolling long-chat summary rides as a message with kind "summary"
  (the server's cleanMessages keeps it verbatim). The readBody limit
  is 1 MB, so attached document text is capped at 60,000 chars on the
  phone.
- **New files:** `Doppelganger/TextClean.swift` (markdown strip for
  display/speech/sentences/export + sentence splitter),
  `ShareExtension/ShareViewController.swift` (share-sheet target
  `DoppelgangerShare`, bundle com.kita.doppelganger.share, embedded in
  the app; it keeps its own copy of the PC address since there is no
  App Group — the PC chat store is the meeting point).
- **Push:** commit `58b62ba6100e704c0c6234204c74c3c41dbfcc19` on
  `main` (23 paths), verified visible in the repo via list_commits +
  get_file_contents spot-checks. Sync record advanced
  (`~/workspace/doppelganger-ios.muse-github-snapshot-sync.json`).
- **Compile fix (Dec 28, 2026):** Codemagic build #2 failed on
  `Doppelganger/SettingsStore.swift:81` — `'self' used in property
  access 'model' before all stored properties are initialized` (the
  one-time model migration read `model` back to write it to defaults
  before the later stored properties were set). Fix: the migration
  now resolves through a local constant (`let resolved =
  SettingsStore.defaultModel; model = resolved; defaults.set(resolved,
  …)`); behavior identical. Also fixed the non-fatal trailing-closure
  warning in `ShareExtension/ShareViewController.swift` by passing
  `onToken:` as a labeled argument instead of a trailing closure in
  an `if let` condition. Pushed as commit
  `c9960fc4cd95f778e951ac1a9e2950375ebf1d35` on `main` (2 paths) and
  verified as repo head — trigger the rebuild on THIS commit.
- **Codemagic: PENDING — handed to the parent agent.** This build
  environment has no Codemagic API token, CLI, or connector (checked
  workspace, env, ~/.config, custom connectors; the API returns 404
  unauthenticated), and prior builds for all of Kita's apps were
  started from the signed-in browser. Parent step: Codemagic app
  `6b32a4c0def0a32a2104bb3d`, workflow `build-doppelganger-ipa`,
  branch `main`, commit `58b62ba6100e704c0c6234204c74c3c41dbfcc19` —
  trigger ONE build, monitor to completion, download
  `Doppelganger.ipa`, verify bundle `com.kita.doppelganger` /
  version 1.1 (2) and sane size vs build 1's 262,361 bytes (build 2
  is larger — share extension), save as
  `~/workspace/Doppelganger-build2.ipa`, then append the build number
  and IPA verification here. If the app's push-triggering is enabled,
  the build may already be running from the push.
- **On-device test priorities (code-unverifiable):** corrected speech
  rate sound; VoiceOver focus landing on chat open; whether the
  Stop→Send focus drop still bites; PhotosPicker behavior on his iOS;
  braille follow-along feel in the sentence reader; dictation's
  audio-session after-effects.

---

# Doppelganger — Build Notes (v1.0, build 1)

## Status

- **iOS source: complete** in this folder (XcodeGen `project.yml` +
  `codemagic.yaml`, same pattern as Bat Box / Yapbuster / Blind Sight).
  Careful self-review done against the other apps' known-good patterns;
  no local Swift toolchain exists here, so Codemagic is the first
  compiler to see it — a fix build may be needed if it objects.
- **PC server work: DONE and verified** (see below).
- **GitHub repo: NOT created.** `create_repository` through the GitHub
  connector fails with the same 403 "Resource not accessible by
  integration" hit on Dec 24 for MomoVision. Repo creation is a browser
  step: signed-in github.com → New repository → `Doppelganger` under
  ASticker4Trying. After that, push these files with the connector's
  `push_files` (branch `main`) and verify they landed.
- **Codemagic: NOT started.** Browser step, as with the other apps: add
  `ASticker4Trying/Doppelganger` as an app in Codemagic (its GitHub App
  already covers his repos), start workflow **build-doppelganger-ipa**
  on branch `main`, download the `Doppelganger.ipa` artifact to
  `~/workspace/Doppelganger-build1.ipa`, and verify the IPA's bundle ID
  (`com.kita.doppelganger`), display name (Doppelganger), and version
  (1.0 / 1) before delivering — e.g. with the verify pattern used for
  Blind Sight (`~/workspace/dat-app/verify_ipa.py`).
- The AppIcon set references `AppIcon1024.png`, which is not in the
  source (binary, cannot go through the text push) — same as his other
  apps' first builds; the builds succeed without it and FlareStore
  installs fine. Add a real icon PNG later if wanted.

Files to push (paths relative to this folder): `.gitignore`,
`README.md`, `BUILD-NOTES.md`, `project.yml`, `codemagic.yaml`, and
everything under `Doppelganger/` (13 Swift files + the two asset
Contents.json files). Do NOT push `server-work/` (PC staging; already
excluded in .gitignore).

## PC server work (done Dec 28, 2026)

Extended the memory-store service (`C:\Users\AStic\memory-store\server.js`,
port 5035, task MuseMemoryStore) with a `/chats` collection in its
existing style, backed by a separate `chats.json` so chat volume can
never evict curated memories:

- `GET /chats` (list, most recently updated first), `GET /chats/:id`,
  `POST /chats`, `PUT /chats/:id`, `DELETE /chats/:id`, `DELETE /chats`,
  `GET /chats/search?q=` (title + message full-text). Cap 200 chats.
- `/health` now also reports the chat count.
- Backup of the pre-change server: `server.js.bak-2026-12-28-pre-doppelganger`
  in the same folder on the PC. Rollback = restore that file and restart
  the task (also kill the detached node holding port 5035 first — the
  task's launcher starts node detached, so Stop-ScheduledTask alone
  does not stop the running server; find it by the port's owning
  process and its `memory-store\server.js` command line).
- Verified live after restart: full /chats CRUD + search (hit and miss),
  and regression checks on every pre-existing endpoint — /memories
  (33 before and after a create/delete round-trip), /context, /notes
  (create/delete), /product (real barcode lookup), /health. Blind
  Sight's endpoints are untouched in behavior.

## Design decisions worth knowing

- Stored chat messages keep role + text (+ a `hasImage` note). The
  photo itself is sent to Ollama in the live request only — base64
  photos are never written into the PC chat log.
- Context pull (feature 8) happens once per chat, at its first
  exchange (and again on the first send after reopening a stored
  chat), folded into the system prompt under the standing
  instructions.
- If the PC does not answer, a chat keeps working locally for the
  session and the status line says it is not saved to the PC yet;
  nothing claims a save that did not happen.
- Read-aloud rate uses the house mapping from Blind Sight
  (UserDefaults `speech.ratePercent`, default 65 → utterance rate).

## Build 2 — Codemagic result (Dec 28, 2026)

- First attempt (Codemagic build #2, commit 58b62ba) FAILED at compile: SettingsStore.swift:81, 'self' used in property access 'model' before all stored properties initialized. Fixed via a local constant in the migration (commit c9960fc4cd95f778e951ac1a9e2950375ebf1d35, verified as repo head); the ShareViewController trailing-closure warning was fixed in the same commit.
- Rebuild (Codemagic build #3, commit c9960fc) SUCCEEDED. IPA verified by Momo directly from the file: bundle com.kita.doppelganger, version 1.1, build 2, share extension com.kita.doppelganger.share present, 527,498 bytes → ~/workspace/Doppelganger-build2.ipa. Delivered to Kita Dec 28, 20:41 CT for FlareStore install. On-device verdict pending (test priorities in the audit handoff: speech rate, focus landing, Stop→Send focus, PhotosPicker behavior, braille follow-along, dictation after-effects, share-sheet arrival).
