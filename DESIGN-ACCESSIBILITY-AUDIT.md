# Doppelganger — Design & Accessibility Audit (build 3)

Audited Dec 31, 2026, at Kita's request ("run the same kind of
audit on Doppelganger"), modeled on the Yapbuster audit of the
same day. Audit only — no code was changed.

Scope: all 16 Swift files in `~/workspace/doppelganger-ios/Doppelganger/`,
the share extension (`ShareExtension/ShareViewController.swift`),
and `project.yml`. Shipped state audited: build 3, version 1.2 (3),
bundle com.kita.doppelganger — PC (Ollama) mode and OpenRouter mode,
PC memory-store integration in both.

Method: read against the reality that VoiceOver at a 65% speech
rate and a Brailliant BI 20X are the entire interface, and against
intended behavior as recorded in `BUILD-NOTES.md` and
`~/workspace/mimic-chat/FEATURE-LIST.md`. This audit supersedes the
Dec 29, 2026 audit (build 1 state, 22 findings — preserved beside
this file as `DESIGN-ACCESSIBILITY-AUDIT-build2-2026-12-29.md`).
Those 22 were implemented in build 2; each was re-checked in the
current source and held (see "Already good" at the end). Features
Kita picked for builds 2–3 are treated as intended, not re-proposed.

**Total: 1 named item (Kita's braille-send request, with the exact
current behavior and the precise fix); 1 memory-pull section with
3 mechanisms; 5 bugs; 9 accessibility; 4 design; 1
performance/reliability note.**

---

## Named item — Braille Screen Input: three-finger swipe up does not send

Kita's request, verbatim intent: "when I swipe up with 3 fingers
in braille typing it sends the message like every other iOS app."

**What the gesture does:** in Braille Screen Input (BSI), a
three-finger swipe up issues the Return key — the same keystroke
the on-screen keyboard's Return key produces. What Return *does*
is decided entirely by the text field that receives it. In
Messages and other chat apps the composer treats Return as
"send," so the gesture sends. In Doppelganger it does not.

**What Doppelganger's composer is:** `ChatView.swift`, the
`composer` view —

```swift
TextField("Message", text: $composerText, axis: .vertical)
  .lineLimit(1...5)
```

That is the whole input configuration. Verified by searching the
entire app and extension source:

- There is **no `.onSubmit`** on the composer — the only
  `onSubmit` in the codebase is `.onSubmit(of: .search)` in
  `ChatListView.swift`, on the chat-search field.
- There is **no `.submitLabel(.send)`** and no `returnKeyType`
  anywhere.
- **Nothing inspects `composerText` for a newline.** The only
  writers are the Send button's capture-and-clear, the dictation
  callbacks, and the voice loop.

**Exact current behavior:** a vertical-axis `TextField` is a
multiline field, and in a multiline field Return is text entry,
not submission. So the BSI three-finger swipe up inserts a
newline character into `composerText` and nothing else happens:
no send, no announcement, no visible change he can detect (the
Send button's disabled check trims whitespace, and a trailing
newline doesn't even change what would be sent). Repeated swipes
stack blank lines against the 5-line limit. The message can only
be sent by finding and double-tapping the Send button.

**Why the one-line SwiftUI fixes do not work here** (checked, so
nobody wastes a build on them):

- `.onSubmit { send() }` is never called for Return in a
  vertical-axis TextField — Return is consumed as text input
  before any submit action exists. `onSubmit` fires for
  single-line fields.
- `.submitLabel(.send)` only relabels the software keyboard's
  return key. It does not change multiline Return behavior, and
  BSI does not consult the label — it sends the key, and the
  field decides.

**The precise fix:** intercept the newline at the point where
user input enters the field, and route it into the exact code
path the Send button uses.

- **Recommended:** back the composer with a `UITextView` wrapped
  in a `UIViewRepresentable`. In the delegate's
  `textView(_:shouldChangeTextIn:replacementText:)`, if
  `replacementText == "\n"`, invoke the same send routine as the
  Send button (capture text, clear the field, `store.send(text:)`,
  honoring the button's existing guards — not while the chat body
  is loading, and an attachments-only message still sends) and
  return `false` so no newline is inserted. Set
  `returnKeyType = .send` for consistency. This is the mechanism
  the chat apps he's comparing against use.
- **Why this route and not a text watcher:** dictation writes
  into `composerText` programmatically (`toggleDictation`'s
  `onPartial`/`onFinal` in `ChatView.swift`). Programmatic sets
  do **not** pass through `shouldChangeTextIn`, so dictated text
  can never trip the send — the app's standing rule "nothing
  sends until he reviews the text and taps Send" survives
  intact. A pure-SwiftUI `.onChange(of: composerText)` heuristic
  (new value = old value plus one inserted `"\n"` → strip and
  send) can approximate it and would also spare dictation and
  pastes in practice, but it is cursor-position guesswork; it is
  the fallback if the UIKit wrapper is rejected, not the fix.
- **Scope:** composer only. The two other vertical-axis fields
  should keep newline-as-text: Settings' standing instructions
  (a genuine multi-line document) and the share extension's
  question field (it has its own labeled Send button; same
  family, far lower stakes — noted under Design 18).

**Status:** pre-approved by Kita in spirit; he triages the audit
item by item, so this is written as a finding, not implemented.

---

## The memory pull — why the model can end up improvising about him

Context for the ranking: the standing open issue is Doppelganger
inventing Plaguebreaker schools instead of using the PC memory
store, whose 12 Plaguebreaker memories are intact. The pull path
is `ChatStore.generateReply` → `PCChatService.contextMemories`.
Three mechanisms in that path can each leave a chat with no
memories at all, silently, for the whole session:

### M1. HIGH — The memory fetch tries only the first PC address; every other PC call tries both
- **Where:** `PCChatService.swift` — `contextMemories(bases:question:)`
  opens with `guard let base = bases.first`. Every other call in
  the same file goes through `data(bases:makeRequest:)`, which
  walks all candidate bases (Tailscale, then home-network) on a
  transport failure — the build-2 LAN-fallback feature.
- **What:** If the Tailscale address doesn't answer but the LAN
  address would, chats still load (they use the fallback) while
  memories silently return `[]`. The chat then runs with no
  remembered facts and no sign anything is missing — the exact
  conditions for confident invention.
- **Fix sketch:** run the context fetch through the same
  candidate-walking path as the rest of the service (keeping its
  short fuse per base).

### M2. HIGH — The fetch is one-shot per chat, and a failed first attempt latches "fetched" forever
- **Where:** `ChatStore.swift` — `generateReply`: inside
  `if !self.contextFetched { … }`, the sequence is
  `contextMemories = await …contextMemories(…)` followed
  unconditionally by `self.contextFetched = true`.
- **What:** `contextMemories` returns `[]` on *any* failure (by
  design — memories never gate a reply, prior audit finding 11).
  But the latch doesn't distinguish "fetched, store had nothing"
  from "fetch never landed." One 2.5-second hiccup at a chat's
  first exchange — PC store busy, Tailscale re-keying — and that
  chat runs memory-free until it is closed and reopened, with the
  failure invisible in the UI and the log.
- **Fix sketch:** latch `contextFetched` only on a fetch that
  actually reached the store (have `contextMemories` report
  reachability, e.g. return an optional), or retry the fetch on
  the next exchange whenever the last one came back unreachable.

### M3. MEDIUM — Retrieval is keyed to the chat's opening question only, for the chat's whole life
- **Where:** `ChatStore.swift` — the same block: the query is
  `history.last { $0.role == "user" }` at the *first* exchange —
  i.e. the first user message — and the result is folded into
  every later system prompt unchanged.
- **What:** A chat that opens with small talk and turns to
  Plaguebreaker an hour later is still working from whatever the
  small talk retrieved (plus the store's own ~6-memory cap per
  query, which is server behavior and out of this audit's reach).
  New topics never re-query. This is a design limit, not a
  malfunction — but it belongs in the same conversation as the
  standing prompt workaround, because it bounds what any prompt
  can recover.
- **Fix sketch:** re-fetch when the retrieval would plausibly
  change — e.g. on each send, query with the latest user message
  and merge (deduplicated) into `contextMemories`, still on the
  short fuse so it can never gate a reply.

**Ruled out as causes:** the store's memories themselves (verified
intact, 12 Plaguebreaker entries, per the Dec 28–29 session
record); the system-prompt assembly (the bullets are correctly
joined and prepended when `contextMemories` is non-empty — the
failure mode is the array being empty, not the prompt ignoring
it); and mode (the pull is deliberately unbranched — it runs in
OpenRouter mode too, off the same PC store).

---

## Bugs (general sweep)

### 1. BUG (HIGH) — A chat whose body fails to load becomes an empty chat he can send into — and sending overwrites the stored history
- **Where:** `ChatStore.swift` — `openChat(summary:)` and its
  fetch task; `send(text:)`; `persistCurrent()`.
- **What:** Opening from the list installs a placeholder
  `ChatConversation(id: summary.id, …, messages: [])` with
  `currentLoading = true`. `send` refuses to run while
  `currentLoading` — the code comment says exactly why: "the save
  that follows would replace the stored history with only the new
  message." But the fetch's `catch` path sets `statusMessage` and
  then `currentLoading = false`, leaving the empty placeholder —
  carrying the chat's *real* store id — as the current chat. From
  that moment Send is enabled, and the first message he sends
  makes `persistCurrent()` call `PCChatService.updateChat` with a
  one-message conversation, which the store saves in place of the
  full history. The failure state also *looks* like a new chat:
  with loading finished and messages empty, `ChatView` shows
  "New chat. Type a message, dictate, or attach a photo."
- **Fix:** on load failure, keep the chat non-sendable until a
  body lands — e.g. leave a distinct "not loaded" state that
  `send` also refuses (with a Retry button that re-runs the
  fetch), instead of clearing `currentLoading` into a usable
  empty chat. At minimum, never let `updateChat` persist a
  conversation whose body was never successfully fetched.

### 2. BUG — Chat delete announces success whether or not the PC deleted anything
- **Where:** `ChatStore.swift` — `deleteChat(id:)`: the PC call
  is `_ = try? await PCChatService.deleteChat(...)`, after which
  the summary is removed locally and `Announce.post("Chat
  deleted.")` fires unconditionally.
- **What:** With the PC off or unreachable, he is told the chat
  is deleted; it reappears on the next list reload. Same family
  as Yapbuster bug 3 (success announced without confirmation).
- **Fix:** check the delete result before announcing; on failure
  say it wasn't deleted and keep (or restore) the row.

### 3. BUG — A reply that stops early carries no mark in the chat itself
- **Where:** `ChatStore.swift` — `finishGeneration` (`.failed`
  with partial text keeps the partial and notes it only in the
  transient `statusMessage`); `OllamaClient.swift` —
  `streamOnce` returns the accumulated text as success if the
  byte stream simply ends without a `done` line.
- **What:** Two roads to the same artifact: a mid-reply failure
  (or an Ollama stream that closes early) leaves a truncated
  reply sitting in the message list indistinguishable from a
  complete one. The status line at the top of the chat is the
  only record, and it is replaced by the next event; when he
  re-reads the chat tomorrow, the cut-off reply reads as whole.
  (A user-stopped reply has the same gap, at lower stakes.)
- **Fix:** mark the message itself — the row already has a notes
  vocabulary ("Text read word for word.", "Document attached:")
  and the label builder in `ChatView.rowLabel` — e.g. a
  `stoppedEarly` flag rendered as "Reply stopped early." Treat
  an Ollama stream that ends without `done` as the failure it
  is, so it takes the marked path.

### 4. BUG — An outbox photo message, after an app relaunch, is answered by a model that never sees the photo
- **Where:** `ChatStore.swift` — `processOutbox()` calls
  `generateReply(imageMessageID:images:)` with
  `sessionImages[item.messageID]`; `sessionImages` is
  session-only by design and empty after a relaunch.
- **What:** `regenerate()` guards exactly this case and refuses
  with a plain explanation ("That reply came from a photo that
  is no longer in this session"). The outbox path doesn't: the
  queued message is generated with no images attached, so the
  model answers a photo question from the caption text alone —
  or from nothing, if the message was photo-only — and the reply
  lands as if it had looked.
- **Fix:** give the outbox path the same guard: if the queued
  message `hasImage` and no session images survive, surface the
  same plain note instead of generating blind.

### 5. BUG — The fallback error text blames the PC even in OpenRouter mode
- **Where:** `ChatStore.swift` — `plain(_:mode:)` ends with
  `return "Check the PC is on and on the same Tailscale
  network."` for any error that isn't a URLError or a known
  client/service error.
- **What:** In OpenRouter mode, an unclassified failure (a
  decoding error, say) is explained as a PC problem, sending him
  to check the wrong machine. The classified paths are good —
  this is only the fallthrough — but the fallthrough is where
  novel failures land.
- **Fix:** make the fallthrough mode-aware, like the URLError
  branch above it already is.

---

## Accessibility

### 6. A11Y (HIGH) — Focus on opening a chat lands on the composer, not the last message, for every chat opened from the list
- **Where:** `ChatView.swift` — `onAppear`'s landing claim
  (`didLandFocus`, 0.35 s delay, `chat?.messages.last` else
  `.composer`); `ChatStore.swift` — `openChat(summary:)`.
- **What:** The build-2 fix for audit finding 7 claims focus on
  the last message when a chat opens. But the list path opens
  the chat with `messages: []` and fetches the body in the
  background. The claim runs once, 0.35 s after appearance,
  against the empty placeholder — so it takes the `else` branch
  and lands on the composer. When the body swaps in a moment
  later, nothing re-runs the claim: `didLandFocus` is already
  true, and there is no `onChange` on `currentLoading` or the
  message count that re-claims. The intended landing works only
  for search-opened chats (`openChat(full:)`), which arrive with
  bodies in hand. In the common path he opens a chat and is
  parked in the message field, swiping up through a conversation
  he probably wanted to hear the end of first.
- **Fix:** re-run the landing claim when the body lands — e.g.
  an `onChange(of: store.currentLoading)` that, when it flips to
  false and focus was never successfully landed on a message,
  claims the last message then.

### 7. A11Y — The open-focus claim is a single fixed 350 ms timer, never retried
- **Where:** `ChatView.swift` — `DispatchQueue.main.asyncAfter(
  deadline: .now() + 0.35)` in `onAppear`; same pattern, smaller,
  in `SentenceReaderView.swift` (`DispatchQueue.main.async`).
- **What:** The Yapbuster B1 family: a claim tied to a guessed
  delay rather than to the view being settled. If the push
  transition or a cold list build runs long, UIKit can drop the
  claim, and `didLandFocus` ensures it is never tried again.
  (Finding 6 is the deterministic version of this failure; this
  is the racy residue that would remain after 6 is fixed.)
- **Fix:** claim from the target element's own appearance in
  addition to the timer, the same remedy the Yapbuster audit
  prescribed for its heading claim.

### 8. A11Y — Regenerate deletes the row his focus is standing on, and the replacement reply never claims it
- **Where:** `ChatView.swift` — the Regenerate custom action /
  More-actions menu on the last reply; the
  `onChange(of: store.isGenerating)` finish handler, which moves
  focus to the finished reply only `if focus == .sendOrStop`;
  `ChatStore.swift` — `regenerate()` removes the last message.
- **What:** He invokes Regenerate from the reply itself, so
  VoiceOver focus is on that message element. `regenerate()`
  removes it from the tree; the element focus was resting on
  ceases to exist and VoiceOver focus falls to the top of the
  screen. When the new reply finishes, the focus-move condition
  doesn't hold (focus isn't on Stop/Send), so nothing directs
  him to the new text — he swipes the length of the chat to find
  the reply he just asked for. "Say it shorter" doesn't have
  this problem (it sends a new message; his row survives).
- **Fix:** when Regenerate is invoked from a row, remember that
  the next finished reply should claim focus (a one-shot flag
  the finish handler checks alongside the `.sendOrStop` case).

### 9. A11Y — The streaming reply's VoiceOver label rewrites itself about ten times a second
- **Where:** `ChatStore.swift` — the `StreamBuffer` flush task
  (100 ms) calling `appendToMessage`, which republishes
  `current`; `ChatView.swift` — `messageRow`'s
  `.accessibilityLabel(rowLabel(...))`, which embeds the full
  (cleaned) content.
- **What:** The buffer fixed the *render* churn (prior audit
  finding 13); the *accessibility* churn remains. The in-progress
  reply is a live element whose label grows with every flush.
  If he swipes to it mid-stream — the natural thing to do while
  waiting — VoiceOver and the braille display are reading a
  label that changes under his finger roughly ten times a
  second; reading restarts and the braille line jumps. There is
  no stable in-progress state for the row: empty content shows
  an accessibility-hidden "…", but the moment tokens land, the
  partial text becomes the label.
- **Fix:** while generation is in flight, give the placeholder
  row a stable label ("Mimic is replying…", matching the
  existing progress text) and publish the full text as its label
  only when generation finishes. The visible text can keep
  streaming; the accessibility label should not.

### 10. A11Y — On the chat list, pin and delete exist only inside the context menu; search-result rows don't have them at all
- **Where:** `ChatListView.swift` — summary rows carry a
  `.contextMenu` (Pin/Unpin, Delete) and nothing else: the file
  contains no `.accessibilityActions` and no `.accessibilityHint`
  (grep-verified). Search-result rows have no context menu
  either.
- **What:** His standing access pattern: actions he can't
  discover are actions that don't exist. A context menu is
  reachable with VoiceOver (double-tap and hold), but nothing on
  the row says actions are available, and the gesture is the
  easiest one to miss. In `ChatView`, by contrast, every message
  action is properly duplicated as VoiceOver custom actions —
  the list is the inconsistent screen. And a chat found through
  search can't be pinned or deleted from its row at all.
- **Fix:** mirror the message-row pattern: add the same Pin and
  Delete as `.accessibilityActions` on summary rows (Delete
  still routes through the existing confirmation dialog), and
  give search-result rows the same menu/actions.

### 11. A11Y — Returning from a chat to the list restores no focus
- **Where:** `ChatListView.swift` — the view has no
  `@AccessibilityFocusState` at all; `ChatView` is pushed via
  `navigationDestination(isPresented:)`.
- **What:** Back out of a chat and VoiceOver lands wherever the
  pop leaves it — in practice the top of the list — so returning
  to a long chat list means re-swiping from the top every time.
  (Yapbuster's lists solve this with `lastOpenedTitleID` restore;
  Doppelganger's list has no equivalent.)
- **Fix:** remember the opened chat's id and claim focus on its
  row when the list reappears, the same pattern as the title
  pages in the sister app.

### 12. A11Y — The rolling summary rewrites the conversation under his finger, unannounced
- **Where:** `ChatStore.swift` — `maybeSummarize(chat:)` runs at
  the head of `generateReply` and replaces all but the last six
  messages with one summary message in the published chat.
- **What:** Summarization is intended (build-2 feature 4) and a
  failed summary changes nothing. But when it fires, messages he
  may be focused on vanish from the tree — the send path starts
  from the composer, so the likeliest collision is the outbox:
  `processOutbox` runs on scene activation and can start a
  generation (and its summary swap) while he is reading the open
  chat. Either way, the swap itself is never announced; the
  earlier conversation simply becomes "Earlier conversation,
  summarized" between one swipe and the next.
- **Fix:** announce the swap when it happens ("Earlier messages
  were summarized to make room."), and don't let an outbox-driven
  generation restructure the chat currently on screen — defer it
  to the same conditions the outbox already respects for
  hijacking (it refuses to steal a *different* chat he's reading;
  the on-screen chat deserves the same care).

### 13. A11Y — The share extension's status changes are never announced
- **Where:** `ShareExtension/ShareViewController.swift` —
  `status` is a plain `Text` in a Form section; the extension
  has no announcement mechanism (`Announcer.swift` is not among
  the extension's sources in `project.yml` — grep-verified).
- **What:** "Sending to Doppelganger…", "Saved to Doppelganger.
  Open the app and it is in your chats.", and the failure text
  all arrive silently. In a share sheet — a cramped, unfamiliar
  surface — he has to go hunting by swipe to learn whether the
  send landed.
- **Fix:** post the same `UIAccessibility` announcements in the
  extension (a small local helper; the extension can't share
  the app's file without a target change), at minimum for the
  saved and failed outcomes.

### 14. A11Y — Send is silently disabled while a chat body loads
- **Where:** `ChatView.swift` — the Send button's `.disabled`
  includes `store.currentLoading`; `ChatStore.send` also guards
  on it silently.
- **What:** The guard itself is right (see Bug 1 for why). But
  during a slow load, the composer accepts text, the Send button
  just doesn't work, and the only explanation is the "Loading
  this chat from the PC…" line at the top of the message area —
  nothing tells him *Send* is what's waiting. (After Bug 1's
  fix, a failed load needs the same honesty, with a Retry.)
- **Fix:** when he activates a disabled-by-loading Send — or
  proactively when a send is attempted during load — announce
  "Still loading this chat from the PC." A disabled button can't
  take the tap, so the practical version is: keep the loading
  line adjacent to the composer state, and announce load
  completion/failure (see also Bug 1).

---

## Design & consistency

### 15. DESIGN — "Wake Mimic" is offered in OpenRouter mode, where it can only correct him; and the awake line can go stale after a mode switch
- **Where:** `ChatView.swift` — the awake-line "Wake Mimic"
  button and the Chat options menu's "Wake Mimic" item are
  unconditional; `ChatStore.swift` — `wakeModel()` in OpenRouter
  mode just announces "There is nothing to wake." Separately,
  `refreshAwakeStatus()` runs on chat appearance, scene
  activation, and generation finish — but nothing observes
  `settings.providerMode`, so after switching modes in Settings
  the chat's awake line keeps describing the old mode until the
  next refresh trigger.
- **What:** Two small mode-clarity leaks in the app whose build-3
  headline is mode clarity. The Settings screen itself does this
  well (only the active mode's section is shown; the footer says
  who is answering) — the chat screen lags behind it.
- **Fix:** hide or relabel Wake in OpenRouter mode (the awake
  line already carries the key status there), and refresh the
  awake text when `providerMode` changes.

### 16. DESIGN — Removing the OpenRouter key has no confirmation, and the key is show-once
- **Where:** `SettingsView.swift` — "Remove OpenRouter key"
  (role: .destructive) calls `settings.setOpenRouterAPIKey("")`
  immediately.
- **What:** Every other destructive action in this app confirms
  — chat delete (both places), by explicit prior-audit rule.
  This one doesn't, and its cost is asymmetric: the key was
  shown once by OpenRouter at creation. A rotor slip here means
  the key is gone, the one on file can't be read back, and he
  has to create a new key (and re-check its cap) before
  OpenRouter mode works again.
- **Fix:** route removal through a confirmation dialog like the
  deletes, naming the consequence ("you'll need a new key from
  OpenRouter to use it again").

### 17. DESIGN — Saving the key announces success without verifying it, and a wrong key stays silent until the first send
- **Where:** `SettingsView.swift` — the Save button announces
  "OpenRouter key saved." unconditionally after
  `setOpenRouterAPIKey`; `KeychainStore.swift` — `set` ignores
  the `SecItemAdd` result; `ChatStore.swift` —
  `loadAvailableModels()` swallows the model-list fetch failure
  with `try?`.
- **What:** If the Keychain write failed, he's told it saved and
  the status row ("Not entered") is the only contradiction. If
  the key is mistyped, Save's follow-up model fetch fails
  silently, the picker keeps his current model, and the first
  actual feedback is a failed *message* with the (good, plain)
  401 wording. The save moment is when he'd want to know.
- **Fix:** after `set`, verify with `KeychainStore.has(...)`
  (the store already refreshes `openRouterKeyPresent` — announce
  from the verified value), and if the post-save model fetch
  fails with an auth error, say so then ("OpenRouter did not
  accept that key") instead of staying silent.

### 18. DESIGN — The share extension keeps its own PC address and model, which silently drift from the app's
- **Where:** `ShareExtension/ShareViewController.swift` — its
  own `share.pcAddress` / `share.model` UserDefaults, pre-filled
  once with the app's defaults; it always talks to the PC
  (Ollama), regardless of the app's mode.
- **What:** The split is deliberate (no App Group; the PC store
  is the meeting point — build-2 feature 12) and the extension
  does show its address/model fields. But if he changes the PC
  address or the everyday model in the app, the extension keeps
  using its stale copies with no sign they differ, and nothing
  in the extension says it is PC-only while the app may be in
  OpenRouter mode. Shares then fail — or answer with a different
  model than the app would — for reasons invisible from either
  surface.
- **Fix:** at minimum, label the extension's fields as its own
  ("Doppelganger app settings don't apply here") so the split is
  a known fact, not a surprise; the fuller fix is an App Group
  so the extension reads the app's address and model.

---

## Performance & reliability

### 19. PERF — The summary trigger is calibrated to the PC model's window, but OpenRouter requests never carry that window
- **Where:** `ChatStore.swift` — `maybeSummarize` triggers on
  `charCount > settings.numCtx * 3`; `OpenRouterClient.swift` —
  its request body has no context-size field at all (the API
  doesn't take one); `SettingsView.swift` — the Context size
  picker is shown only in PC mode.
- **What:** Not a bug today — Haiku's window is large, and
  summarizing early is harmless. Noted for the coupling: in
  OpenRouter mode, when and whether a long chat gets summarized
  is decided by a setting that belongs to the other backend and
  isn't shown on screen. If a smaller-window OpenRouter model is
  ever picked, the trigger could just as easily fire too *late*.
  No fix proposed beyond keeping the coupling visible; if it is
  ever revisited, the trigger wants a per-mode value.

---

## What code alone could not verify (needs his on-device test)

- **The BSI gesture's key event on his iOS build.** The code
  half is certain — nothing in the composer consumes Return as
  send, so the gesture cannot send today. Whether iOS delivers
  BSI's three-finger swipe up to the field as a plain `"\n"`
  insertion (the documented behavior) is confirmable in ten
  seconds on device: swipe it, then check whether the message
  field gained a blank line.
- **Whether the 350 ms focus claim survives the push transition
  on his phone** (finding 7) — the deterministic failure
  (finding 6) is provable from code; the race is not.
- **Where VoiceOver focus actually lands after Regenerate** on
  his iOS version (finding 8) — element removal drops focus as a
  rule, but the exact landing spot is a device observation.
- **How the store's `/context` ranks and caps its ~6 memories**
  — server behavior, outside this source tree; M1–M3 are the
  app-side mechanisms regardless of what the server returns.
- **Whether VoiceOver re-reads the streaming row's label on
  every flush** (finding 9) — the label *changes* at that rate
  from code; how rudely his iOS build interrupts for it is a
  device observation.

## Already good (checked, no finding)

- **The prior audit's 22 findings held.** Spot-verified in the
  current source: delete confirmations in both places; the
  TextClean render layer feeding screen, VoiceOver, speech,
  copy, export, and the sentence reader; the honest rate mapping
  (65% → 0.65 on AVSpeech's scale — his VoiceOver reference
  speed, computed as `0.5 × percent/50`, clamped to the valid
  range); instant chat open with background fetch; one
  VoiceOver element per message with the full action set as
  custom actions *and* visible buttons; the short-fuse context
  session; shared URLSessions everywhere (no per-call leak);
  the 100 ms StreamBuffer; the summaries-only list with a
  labeled Reload button; 2048-pixel text photos; export always
  present with a failure announcement; the sentence splitter's
  merge rules and compute-once; real empty states; speech
  stopping on tab switch.
- **Error wording is plain and mostly mode-aware:**
  `ChatStore.plain` names the PC vs OpenRouter correctly for
  transport failures, a 401 reads "OpenRouter did not accept
  the key. Check the key in Settings.", and a failed search is
  never reported as an empty one.
- **The key's hygiene is right:** Keychain-only
  (AfterFirstUnlockThisDeviceOnly, own bundle service), never
  in UserDefaults, never in a published property, read at the
  moment of use; the draft field clears on save.
- **Dictation's audio-session after-effect is handled:**
  `SpeechController.speak` re-asserts `.playback` before
  speaking, so read-aloud after dictation isn't left in the
  record configuration. Dictation itself never auto-sends
  outside the (intended) voice loop.
- **Interruption discipline:** speech stops on send, dictate,
  attach, navigate, and tab switch; the voice loop's
  speech-finished closure guards on the store's flag, so a
  dismissed chat's leftover closure can't restart listening.
- **Chat-list dates parse:** the store stamps with
  `toISOString()` (fractional seconds — `server-work/server.js`),
  matching the list's `ISO8601DateFormatter` configuration, so
  subtitles show their "last active" times as intended.
- **Version values agree:** `project.yml` carries 1.2 / 3 in
  both targets' build settings and Info.plist properties.
