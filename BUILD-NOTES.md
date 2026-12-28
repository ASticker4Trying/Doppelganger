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
