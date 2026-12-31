import Foundation

/// Owns the chat list, the open conversation, and generation.
/// Chats live on the PC (Kita's amendment): every mutation is saved
/// to the memory store's /chats collection. When the PC does not
/// answer, the chat is kept locally for the session and the status
/// line says so plainly — nothing pretends to be saved that is not.
///
/// Build 2: the list runs on summaries (no message bodies cross
/// the wire until a chat is opened); opening a chat is instant and
/// the freshness fetch lands in the background; a message composed
/// while the PC is unreachable goes to a persistent outbox and is
/// sent when the PC answers again; long chats roll a summary of
/// their older turns forward instead of silently forgetting them.
@MainActor
final class ChatStore: ObservableObject {
  enum ListState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
  }

  @Published var summaries: [ChatSummary] = []
  @Published var listState: ListState = .idle
  /// A plain line shown in the list itself: a failed search (audit
  /// finding 4) or a failed refresh over cached chats (finding 15).
  @Published var listStatusMessage: String?
  @Published var current: ChatConversation?
  /// True while an opened chat's full body is still being fetched.
  @Published var currentLoading = false
  /// True when an opened chat's body fetch failed: the chat on
  /// screen is an empty placeholder carrying the real store id,
  /// sending stays refused, and a Retry is offered (build 4,
  /// audit bug 1).
  @Published var currentLoadFailed = false
  @Published var isGenerating = false
  /// Plain-language status shown at the top of the open chat:
  /// save failures, stopped replies, unreachable PC.
  @Published var statusMessage: String?
  /// The awake-status line (feature 3): which model is loaded on
  /// the PC right now, in plain words.
  @Published var modelAwakeText: String?
  @Published var searchResults: [ChatConversation]?
  /// The reply that most recently finished, so the view can move
  /// VoiceOver focus to it (audit finding 8).
  @Published var lastFinishedMessageID: String?

  // Composer attachments, waiting to ride with the next message.
  @Published var pendingImages: [Data] = []
  @Published var pendingDocumentName: String?
  @Published var pendingDocumentText: String?
  @Published var pendingQuote: String?
  /// Word-for-word photo read (feature 14) armed for the next send.
  @Published var verbatimPhoto = false

  /// True while the voice conversation loop (feature 7) is running:
  /// replies are spoken even when auto-read is off, and the view
  /// listens again when speech finishes.
  var voiceLoopActive = false

  let settings: SettingsStore
  let speech: SpeechController

  private var generationTask: Task<Void, Never>?
  /// Memories pulled for the open chat from the PC store, folded
  /// into the system prompt. Build 4 (audit M3): re-queried when
  /// a new question arrives and merged, not fetched once for the
  /// chat's whole life.
  private var contextMemories: [String] = []
  /// The latest user question the memory store has actually been
  /// queried with for this chat. A fetch that never reached the
  /// store does not set this (build 4, audit M2), so the next
  /// exchange retries instead of the chat running memory-free
  /// for its whole session off one hiccup.
  private var lastContextQuery: String?
  /// Rolling-summary bookkeeping (build 4, chat commits): which
  /// chat the record summary was last refreshed for, and how
  /// many visible messages it covered. Session-level only — a
  /// summary fetched with a reopened chat is adopted on first
  /// refresh check.
  private var summaryChatID: String?
  private var summaryMessageCount = 0
  /// Whether the open chat's full body has actually been fetched
  /// (or the chat was created here). Sending and saving are
  /// refused while this is false, so a failed load can never
  /// overwrite the stored history with a stub (build 4, bug 1).
  private var currentBodyLoaded = true
  /// Set by regenerate(): the view moves VoiceOver focus to the
  /// replacement reply when it finishes (build 4, finding 8).
  var replyFocusArmed = false
  /// Photos sent this session, keyed by their message's id, so
  /// Regenerate can show the model the same photo again (audit
  /// finding 2). Session-only by design: photos are never stored.
  private var sessionImages: [String: [Data]] = [:]
  /// Pinned chat ids (feature 18), kept on the phone; the store's
  /// chat shape has no pin field.
  private var pinnedIDs: Set<String> = []
  /// Messages waiting for the PC (feature 6), persisted on the
  /// phone so they survive a relaunch.
  private var outbox: [OutboxItem] = []
  private var isProcessingOutbox = false
  private var autoTitlePending = false
  private var saveWasFailing = false

  init() {
    let settings = SettingsStore()
    self.settings = settings
    self.speech = SpeechController()
    speech.ratePercentProvider = { [settings] in settings.speechRatePercent }
    pinnedIDs = Set(UserDefaults.standard.stringArray(forKey: "chats.pinnedIDs") ?? [])
    if let data = UserDefaults.standard.data(forKey: "outbox.items"),
      let items = try? JSONDecoder().decode([OutboxItem].self, from: data)
    {
      outbox = items
    }
  }

  // MARK: - List

  func loadChats() async {
    if summaries.isEmpty { listState = .loading }
    do {
      let fetched = try await PCChatService.listSummaries(bases: settings.memoryBaseURLs)
      summaries = Self.sorted(fetched, pinned: pinnedIDs)
      listState = .loaded
      listStatusMessage = nil
      Task { await processOutbox() }
    } catch {
      if summaries.isEmpty {
        listState = .failed("Chats could not be loaded. The PC did not answer — check it is on, then try again.")
      } else {
        // Stale data must never pose as current (audit finding 15).
        listStatusMessage = "Could not refresh. Showing chats from earlier."
      }
    }
  }

  func search(query: String) async {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      searchResults = nil
      return
    }
    do {
      searchResults = try await PCChatService.searchChats(bases: settings.memoryBaseURLs, query: trimmed)
      listStatusMessage = nil
    } catch {
      // A failed search is not an empty search (audit finding 4):
      // the failure is announced and shown in the list, and the
      // result set is only ever set on success.
      searchResults = nil
      listStatusMessage = "Search did not run. The PC did not answer."
      Announce.post("Search did not run. The PC did not answer.")
    }
  }

  func clearSearch() {
    searchResults = nil
  }

  // MARK: - Pins (feature 18)

  func isPinned(_ id: String) -> Bool { pinnedIDs.contains(id) }

  func togglePin(id: String) {
    if pinnedIDs.contains(id) {
      pinnedIDs.remove(id)
      Announce.post("Chat unpinned.")
    } else {
      pinnedIDs.insert(id)
      Announce.post("Chat pinned to the top.")
    }
    UserDefaults.standard.set(Array(pinnedIDs), forKey: "chats.pinnedIDs")
    summaries = Self.sorted(summaries, pinned: pinnedIDs)
  }

  static func sorted(_ list: [ChatSummary], pinned: Set<String>) -> [ChatSummary] {
    list.filter { pinned.contains($0.id) } + list.filter { !pinned.contains($0.id) }
  }

  // MARK: - Opening and starting chats

  func startNewChat() {
    speech.stop()
    generationTask?.cancel()
    isGenerating = false
    current = ChatConversation(title: "New chat", model: settings.activeModel)
    currentLoading = false
    currentLoadFailed = false
    currentBodyLoaded = true
    contextMemories = []
    lastContextQuery = nil
    statusMessage = nil
    lastFinishedMessageID = nil
    autoTitlePending = false
    clearPending()
  }

  /// Opens a chat from the list. The chat screen appears at once
  /// (audit finding 6); the full body is fetched in the background
  /// and swapped in when it lands.
  func openChat(summary: ChatSummary) {
    speech.stop()
    generationTask?.cancel()
    isGenerating = false
    statusMessage = nil
    lastFinishedMessageID = nil
    autoTitlePending = false
    clearPending()
    contextMemories = []
    lastContextQuery = nil
    current = ChatConversation(
      id: summary.id, title: summary.title, model: summary.model, messages: [])
    currentLoading = true
    currentLoadFailed = false
    currentBodyLoaded = false
    Task { [weak self] in
      await self?.fetchBody(id: summary.id)
    }
  }

  /// Fetches an opened chat's full body and swaps it in. On
  /// failure the chat stays an unloaded placeholder: the load is
  /// marked failed, sending and saving stay refused (build 4,
  /// audit bug 1 — build 3 cleared the loading flag into a usable
  /// empty chat, and the first send overwrote the stored history
  /// with just that message), and the failure is announced, with
  /// a Retry on screen.
  private func fetchBody(id: String) async {
    do {
      let fresh = try await PCChatService.getChat(bases: settings.memoryBaseURLs, id: id)
      guard current?.id == id else { return }
      current = fresh
      currentBodyLoaded = true
      currentLoadFailed = false
      currentLoading = false
      Announce.post("Chat loaded.")
    } catch {
      guard current?.id == id else { return }
      currentLoadFailed = true
      currentLoading = false
      statusMessage = "The full chat could not be loaded. The PC did not answer."
      Announce.post("The full chat could not be loaded. The PC did not answer.")
    }
  }

  /// The Retry on the failed-load state: runs the body fetch
  /// again for the chat still on screen.
  func retryLoadCurrent() {
    guard let chat = current, !chat.isLocalOnly, !currentLoading else { return }
    let id = chat.id
    currentLoading = true
    currentLoadFailed = false
    statusMessage = nil
    Task { [weak self] in
      await self?.fetchBody(id: id)
    }
  }

  /// Opens a chat whose full body is already in hand (a search
  /// result), refreshing it in the background like build 1 did.
  func openChat(full chat: ChatConversation) {
    speech.stop()
    generationTask?.cancel()
    isGenerating = false
    statusMessage = nil
    lastFinishedMessageID = nil
    autoTitlePending = false
    clearPending()
    contextMemories = []
    lastContextQuery = nil
    current = chat
    currentLoading = false
    currentLoadFailed = false
    currentBodyLoaded = true
    guard !chat.isLocalOnly else { return }
    Task { [weak self] in
      guard let self else { return }
      if let fresh = try? await PCChatService.getChat(bases: self.settings.memoryBaseURLs, id: chat.id),
        self.current?.id == chat.id
      {
        self.current = fresh
      }
    }
  }

  private func clearPending() {
    pendingImages = []
    pendingDocumentName = nil
    pendingDocumentText = nil
    pendingQuote = nil
    verbatimPhoto = false
  }

  // MARK: - Sending

  var canSend: Bool { current != nil && !isGenerating }

  func send(text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty || !pendingImages.isEmpty || pendingDocumentText != nil else { return }
    guard !isGenerating else { return }
    // Never send into a chat whose body is still loading — or
    // whose load failed: the save that follows would replace the
    // stored history with only the new message (build 4, bug 1).
    guard !currentLoading, currentBodyLoaded else { return }
    speech.stop()
    if current == nil { startNewChat() }
    guard var chat = current else { return }
    let images = pendingImages
    let userMessage = ChatMessage(
      role: "user",
      content: trimmed,
      hasImage: images.isEmpty ? nil : true,
      imageCount: images.isEmpty ? nil : images.count,
      attachmentName: pendingDocumentName,
      attachmentText: pendingDocumentText,
      verbatimText: (verbatimPhoto && !images.isEmpty) ? true : nil,
      quotedText: pendingQuote
    )
    if !images.isEmpty { sessionImages[userMessage.id] = images }
    let isFirstUserMessage = !chat.messages.contains { $0.role == "user" }
    chat.messages.append(userMessage)
    if isFirstUserMessage {
      chat.title = !trimmed.isEmpty
        ? String(trimmed.prefix(60))
        : (pendingDocumentName ?? "Photo question")
      autoTitlePending = true
    }
    chat.model = settings.activeModel
    current = chat
    clearPending()
    Announce.post("Message sent.")
    generateReply(imageMessageID: userMessage.id, images: images.isEmpty ? nil : images)
  }

  func stopGenerating() {
    generationTask?.cancel()
  }

  func regenerate() {
    guard !isGenerating, var chat = current else { return }
    guard let last = chat.messages.last, last.role == "assistant" else { return }
    guard let userMessage = chat.messages.dropLast().last(where: { $0.role == "user" }) else { return }
    var images: [Data]?
    if userMessage.hasImage == true {
      // The regenerated reply must be written by a model that can
      // see the photo again (audit finding 2). If the photo is
      // gone from this session, say so instead of faking a look.
      guard let stored = sessionImages[userMessage.id] else {
        let note = "That reply came from a photo that is no longer in this session, so it cannot be regenerated."
        statusMessage = note
        Announce.post(note)
        return
      }
      images = stored
    }
    speech.stop()
    chat.messages.removeLast()
    current = chat
    // Regenerate was invoked from the reply itself, which is
    // about to be removed from under VoiceOver focus: arm the
    // flag so the view moves focus to the replacement reply when
    // it finishes (build 4, audit finding 8).
    replyFocusArmed = true
    generateReply(imageMessageID: userMessage.id, images: images)
  }

  /// "Say it shorter" (feature 10): a plain follow-up asking for
  /// the last reply again, briefly. It lives in the chat log like
  /// any other message — nothing hidden.
  func shortenLastReply() {
    guard !isGenerating, let chat = current,
      let last = chat.messages.last, last.role == "assistant"
    else { return }
    send(text: "Say it shorter.")
  }

  private func generateReply(imageMessageID: String?, images: [Data]?, allowSummarize: Bool = true) {
    guard let chat = current else { return }
    isGenerating = true
    statusMessage = nil
    let lastUserID = imageMessageID

    generationTask = Task { [weak self] in
      guard let self else { return }
      var working = chat
      // Long chats: fold the older turns into a summary message
      // before building the request (feature 4). An outbox-driven
      // generation skips the swap when this chat is the one on
      // screen, so the conversation is never restructured under
      // his finger (build 4, audit finding 12).
      if allowSummarize, await self.maybeSummarize(chat: &working) {
        Announce.post("Earlier messages were summarized to make room.")
      }
      if Task.isCancelled {
        self.isGenerating = false
        self.generationTask = nil
        return
      }
      let placeholder = ChatMessage(role: "assistant", content: "")
      working.messages.append(placeholder)
      self.current = working
      let placeholderID = placeholder.id
      let history = Array(working.messages.dropLast())

      // Standing instructions first, then the braille-clean
      // shaping when it is on, then the memories the PC store
      // picks for the latest question (on the service's short
      // fuse, audit finding 11: memories never gate a reply).
      var systemParts: [String] = []
      let instructions = self.settings.standingInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
      if !instructions.isEmpty { systemParts.append(instructions) }
      if self.settings.brailleCleanFormatting {
        systemParts.append(
          "Answer in short, plain sentences. Do not use markdown formatting, bullet lists, headings, or tables.")
      }
      // Memory pull (build 4, audit M1–M3): the store is queried
      // with the latest user message — at the first exchange, and
      // again whenever a new question arrives — and the results
      // merge into what the chat already holds. The query is
      // only marked done when a base actually answered, so a
      // failed fetch retries on the next exchange instead of
      // latching the chat memory-free for its whole session.
      let latestQuestion = history.last { $0.role == "user" }?.content ?? ""
      if !latestQuestion.isEmpty, latestQuestion != self.lastContextQuery {
        let result = await PCChatService.contextMemories(
          bases: self.settings.memoryBaseURLs, question: latestQuestion)
        if result.reached {
          self.lastContextQuery = latestQuestion
          for memory in result.memories where !self.contextMemories.contains(memory) {
            self.contextMemories.append(memory)
          }
        }
      }
      if !self.contextMemories.isEmpty {
        let bullets = self.contextMemories.map { "- " + $0 }.joined(separator: "\n")
        systemParts.append("Things you remember about the person you are talking with:\n" + bullets)
      }
      // Pull-back (build 4, chat commits): the open chat's
      // stored record summary comes back into context alongside
      // the /context memories — this is how a continued chat
      // remembers itself after the in-app history compacted or
      // the app relaunched. The record's rolling summary is the
      // freshest account; when the record has none, the
      // compaction summary message rides instead (build 2's
      // behavior, unchanged).
      let recordSummary = working.summary?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
      if settings.chatSummarySync, !recordSummary.isEmpty {
        systemParts.append("Summary of this conversation so far:\n" + recordSummary)
      } else if let summary = history.first(where: { $0.isSummary }) {
        systemParts.append("Summary of the earlier part of this conversation:\n" + summary.content)
      }
      var outgoing: [OllamaClient.OutgoingMessage] = []
      if !systemParts.isEmpty {
        outgoing.append(.init(role: "system", content: systemParts.joined(separator: "\n\n")))
      }
      for message in history where !message.isSummary {
        var content = message.content
        if let quoted = message.quotedText, !quoted.isEmpty {
          content = "About this earlier reply of yours:\n\"\(quoted)\"\n\n" + content
        }
        if let document = message.attachmentText, !document.isEmpty {
          content += "\n\n[Document: \(message.attachmentName ?? "attached document")]\n" + document
        }
        if message.verbatimText == true {
          content += "\n\nTranscribe all the text in the attached photo exactly, word for word. Do not add any commentary."
        }
        let messageImages = (message.id == lastUserID)
          ? (images ?? []).map { $0.base64EncodedString() }
          : []
        outgoing.append(.init(role: message.role, content: content, images: messageImages))
      }

      // Stream through a buffer, flushed to the published chat at
      // a capped rate (audit finding 13).
      let buffer = StreamBuffer()
      let flushTask = Task { [weak self] in
        while !Task.isCancelled {
          try? await Task.sleep(nanoseconds: 100_000_000)
          let piece = buffer.drain()
          if !piece.isEmpty {
            self?.appendToMessage(id: placeholderID, piece: piece)
          }
        }
      }
      do {
        let full = try await self.streamReply(messages: outgoing) { piece in
          buffer.append(piece)
        }
        flushTask.cancel()
        let rest = buffer.drain()
        if !rest.isEmpty { self.appendToMessage(id: placeholderID, piece: rest) }
        self.finishGeneration(placeholderID: placeholderID, finalText: full, outcome: .success, userMessageID: lastUserID)
      } catch is CancellationError {
        flushTask.cancel()
        let rest = buffer.drain()
        if !rest.isEmpty { self.appendToMessage(id: placeholderID, piece: rest) }
        self.finishGeneration(placeholderID: placeholderID, finalText: nil, outcome: .cancelled, userMessageID: lastUserID)
      } catch {
        flushTask.cancel()
        self.finishGeneration(placeholderID: placeholderID, finalText: nil, outcome: .failed(error), userMessageID: lastUserID)
      }
    }
  }

  private enum GenerationOutcome {
    case success
    case cancelled
    case failed(Error)
  }

  private func finishGeneration(placeholderID: String, finalText: String?, outcome: GenerationOutcome, userMessageID: String?) {
    isGenerating = false
    generationTask = nil
    guard var chat = current,
      let index = chat.messages.firstIndex(where: { $0.id == placeholderID })
    else { return }
    let partial = chat.messages[index].content
    switch outcome {
    case .success:
      chat.messages[index].content = finalText ?? partial
      current = chat
      lastFinishedMessageID = placeholderID
      Announce.post("Reply finished.")
      if (settings.autoReadAloud || voiceLoopActive), !chat.messages[index].content.isEmpty {
        speech.speak(chat.messages[index].content, messageID: placeholderID)
      }
      if autoTitlePending {
        autoTitlePending = false
        Task { await self.makeTitle() }
      }
    case .cancelled:
      if partial.isEmpty {
        chat.messages.remove(at: index)
      } else {
        // The partial reply stays, marked in the chat itself —
        // the status line alone is replaced by the next event
        // (build 4, audit bug 3).
        chat.messages[index].stoppedEarly = true
      }
      current = chat
      statusMessage = "Reply stopped."
      Announce.post("Reply stopped.")
    case .failed(let error):
      if partial.isEmpty {
        chat.messages.remove(at: index)
        statusMessage = "The reply did not arrive. \(Self.plain(error, mode: settings.providerMode))"
      } else {
        chat.messages[index].stoppedEarly = true
        statusMessage = "The reply stopped early. \(Self.plain(error, mode: settings.providerMode))"
      }
      current = chat
      Announce.post("The reply did not arrive.")
      // A transport failure with nothing received means whoever
      // answers is unreachable: the message goes to the outbox
      // (feature 6) and is sent when they answer again.
      if error is URLError, partial.isEmpty, let messageID = userMessageID,
        !outbox.contains(where: { $0.messageID == messageID })
      {
        outbox.append(OutboxItem(chat: chat, messageID: messageID))
        saveOutbox()
        if settings.providerMode == .openRouter {
          statusMessage = "OpenRouter did not answer. Your message is in the outbox and will be sent when it is back."
          Announce.post("OpenRouter did not answer. Your message will be sent when it is back.")
        } else {
          statusMessage = "The PC did not answer. Your message is in the outbox and will be sent when the PC is back."
          Announce.post("The PC did not answer. Your message will be sent when the PC is back.")
        }
      }
    }
    Task {
      await self.persistCurrent()
      // The rolling record summary refreshes after the commit
      // lands, so a brand-new chat already has its store id
      // (build 4, chat commits).
      if case .success = outcome {
        await self.refreshRollingSummary()
      }
    }
    Task { await self.refreshAwakeStatus() }
    Task { await self.processOutbox() }
  }

  private func appendToMessage(id: String, piece: String) {
    guard var chat = current,
      let index = chat.messages.firstIndex(where: { $0.id == id })
    else { return }
    chat.messages[index].content += piece
    current = chat
  }

  // MARK: - Backends (build 3)

  /// One streamed reply from whoever answers in the current
  /// mode. The PC path is builds 1–2 unchanged; the OpenRouter
  /// path needs its endpoint and the Keychain key, and fails
  /// plainly when either is missing. Everything around the call —
  /// the buffer, announcements, stop, save, memory pull — is
  /// shared, and the memory pull above runs off the PC store in
  /// both modes.
  private func streamReply(
    messages: [OllamaClient.OutgoingMessage],
    onToken: @escaping (String) -> Void
  ) async throws -> String {
    switch settings.providerMode {
    case .pc:
      return try await OllamaClient.streamChat(
        bases: settings.ollamaBaseURLs,
        model: settings.model,
        messages: messages,
        numCtx: settings.numCtx,
        onToken: onToken
      )
    case .openRouter:
      guard let endpoint = settings.openRouterBaseURL else {
        throw OpenRouterClient.ClientError.badAddress
      }
      guard let key = settings.openRouterAPIKey else {
        throw OpenRouterClient.ClientError.noKey
      }
      return try await OpenRouterClient.streamChat(
        endpoint: endpoint,
        apiKey: key,
        model: settings.openRouterModel,
        messages: messages,
        onToken: onToken
      )
    }
  }

  /// One non-streaming completion from the current backend, for
  /// the housekeeping calls (rolling summary, auto-title).
  private func completeReply(messages: [OllamaClient.OutgoingMessage]) async throws -> String {
    switch settings.providerMode {
    case .pc:
      return try await OllamaClient.complete(
        bases: settings.ollamaBaseURLs,
        model: settings.model,
        messages: messages,
        numCtx: settings.numCtx
      )
    case .openRouter:
      guard let endpoint = settings.openRouterBaseURL else {
        throw OpenRouterClient.ClientError.badAddress
      }
      guard let key = settings.openRouterAPIKey else {
        throw OpenRouterClient.ClientError.noKey
      }
      return try await OpenRouterClient.complete(
        endpoint: endpoint,
        apiKey: key,
        model: settings.openRouterModel,
        messages: messages
      )
    }
  }

  // MARK: - Long-chat summary (feature 4)

  /// When the visible history outgrows a safe share of the
  /// context window, the older turns (all but the last six) are
  /// replaced by one summary message, which rides in the stored
  /// chat and is folded into the system prompt from then on. A
  /// failed summary changes nothing — the chat just goes on.
  /// Returns whether the swap happened, so the caller can
  /// announce it (build 4, audit finding 12).
  private func maybeSummarize(chat: inout ChatConversation) async -> Bool {
    let visible = chat.messages.filter { !$0.isSummary }
    let existingSummary = chat.messages.first { $0.isSummary }?.content
    let charCount = visible.reduce(0) {
      $0 + $1.content.count + ($1.attachmentText?.count ?? 0) + ($1.quotedText?.count ?? 0)
    }
    guard charCount > settings.numCtx * 3, visible.count > 8 else { return false }
    let keep = Array(visible.suffix(6))
    let cut = Array(visible.dropLast(6))
    var parts: [String] = []
    if let existingSummary {
      parts.append("Summary of the earlier conversation:\n\(existingSummary)")
    }
    parts.append(
      "Conversation to summarize:\n"
        + cut.map { "\($0.role == "user" ? "User" : "Assistant"): \($0.content)" }
          .joined(separator: "\n"))
    let prompt = parts.joined(separator: "\n\n")
      + "\n\nWrite a compact summary of this conversation so far: the topics, decisions, and any facts worth remembering. Plain sentences only."
    guard let raw = try? await completeReply(
      messages: [.init(role: "user", content: prompt)]
    ) else { return false }
    let summary = TextClean.plain(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !summary.isEmpty else { return false }
    let summaryMessage = ChatMessage(role: "system", content: summary, kind: "summary")
    chat.messages = [summaryMessage] + keep
    return true
  }

  // MARK: - Chat commits: the rolling record summary (build 4)

  /// Keeps the open chat's PC record carrying a summary of the
  /// conversation so far, alongside the full transcript that
  /// persistCurrent already commits after every completed
  /// exchange — so the record is complete and self-describing
  /// even if the app dies mid-chat, and a reopened chat can pull
  /// its summary back into context (see generateReply).
  ///
  /// Discipline, per the M2 lesson: best-effort and silent. A
  /// failure — PC unreachable, backend error, an empty answer —
  /// changes nothing and latches nothing; the cadence check runs
  /// again after the next exchange. Runs after a reply finishes,
  /// never in the reply's path, so reaching the PC can never
  /// block chatting. Cadence: a first summary once a chat has
  /// two messages, then a refresh whenever the chat has grown
  /// by six messages since the summary was written.
  private func refreshRollingSummary() async {
    guard settings.chatSummarySync,
      let chat = current, !chat.isLocalOnly
    else { return }
    let visible = chat.messages.filter { !$0.isSummary }
    guard visible.count >= 2 else { return }
    if chat.summary != nil {
      if summaryChatID == chat.id {
        guard visible.count - summaryMessageCount >= 6 else { return }
      } else {
        // A summary arrived with the fetched record and this
        // session has not stamped it: adopt the current count
        // as its stamp and let the cadence run from here.
        summaryChatID = chat.id
        summaryMessageCount = visible.count
        return
      }
    }
    var parts: [String] = []
    if let existing = chat.summary, !existing.isEmpty {
      parts.append("Summary so far:\n\(existing)")
    }
    if let compaction = chat.messages.first(where: { $0.isSummary }) {
      parts.append("Summary of the earliest part:\n\(compaction.content)")
    }
    parts.append(
      "Conversation:\n"
        + visible.map { "\($0.role == "user" ? "User" : "Assistant"): \($0.content)" }
          .joined(separator: "\n"))
    let prompt = parts.joined(separator: "\n\n")
      + "\n\nWrite a compact summary of this conversation so far: the topics, decisions, and any facts worth remembering. Plain sentences only."
    guard let raw = try? await completeReply(
      messages: [.init(role: "user", content: prompt)]
    ) else { return }
    let summary = TextClean.plain(raw).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !summary.isEmpty,
      var updated = current, updated.id == chat.id,
      updated.messages.filter({ !$0.isSummary }).count == visible.count
    else { return }
    updated.summary = summary
    current = updated
    summaryChatID = chat.id
    summaryMessageCount = visible.count
    await persistCurrent()
  }

  // MARK: - Auto-title (feature 18)

  /// After a chat's first exchange, the model names the chat from
  /// what was actually said, replacing the provisional first-words
  /// title. Best-effort: a failure leaves the provisional title.
  private func makeTitle() async {
    guard let chat = current, chat.messages.count >= 2 else { return }
    let chatID = chat.id
    let firstUser = chat.messages.first { $0.role == "user" }?.content ?? ""
    let firstReply = chat.messages.first { $0.role == "assistant" }?.content ?? ""
    guard !firstUser.isEmpty else { return }
    let prompt = """
      Write a short title, at most six words, for a conversation that begins like this.

      User: \(String(firstUser.prefix(300)))
      Assistant: \(String(firstReply.prefix(300)))

      Reply with only the title. No quotes, and no punctuation at the end.
      """
    guard let raw = try? await completeReply(
      messages: [.init(role: "user", content: prompt)]
    ) else { return }
    var title = TextClean.plain(raw)
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    if title.count > 60 { title = String(title.prefix(60)) }
    guard !title.isEmpty, var updated = current, updated.id == chatID else { return }
    updated.title = title
    current = updated
    await persistCurrent()
  }

  // MARK: - Outbox (feature 6)

  private func saveOutbox() {
    if let data = try? JSONEncoder().encode(outbox) {
      UserDefaults.standard.set(data, forKey: "outbox.items")
    }
  }

  /// Sends what the outbox holds, oldest first. Never hijacks a
  /// stored chat he is actively reading; one message per pass —
  /// when its reply lands, the next pass is chained from
  /// finishGeneration's persist.
  func processOutbox() async {
    guard !isProcessingOutbox, !isGenerating, let item = outbox.first else { return }
    if let cur = current, cur.id != item.chat.id, !cur.isLocalOnly { return }
    // A queued photo message whose photo did not survive the
    // relaunch must not be answered blind (build 4, audit
    // bug 4): regenerate() has always refused this case with a
    // plain note; the outbox path now does the same, and the
    // item leaves the queue instead of retrying forever.
    if let message = item.chat.messages.first(where: { $0.id == item.messageID }),
      message.hasImage == true, sessionImages[item.messageID] == nil
    {
      let note = "A queued message was not sent: its photo is no longer in this session, so it cannot be answered."
      statusMessage = note
      Announce.post(note)
      outbox.removeFirst()
      saveOutbox()
      return
    }
    isProcessingOutbox = true
    defer { isProcessingOutbox = false }
    let onScreenID = current?.id
    current = item.chat
    // The outbox snapshot is the chat's full body, in hand.
    currentBodyLoaded = true
    currentLoadFailed = false
    contextMemories = []
    lastContextQuery = nil
    let savedOK = await persistCurrent()
    guard savedOK, let chat = current else { return }
    outbox.removeFirst()
    saveOutbox()
    if let index = chat.messages.firstIndex(where: { $0.id == item.messageID }),
      index == chat.messages.count - 1
    {
      generateReply(
        imageMessageID: item.messageID, images: sessionImages[item.messageID],
        allowSummarize: onScreenID != item.chat.id)
    }
  }

  // MARK: - Saving

  /// Saves the open chat to the PC, adopting the store's id and
  /// stamps. Failure is announced, not just written on a status
  /// line he may never swipe to (audit finding 9) — and so is
  /// recovery, once.
  @discardableResult
  func persistCurrent() async -> Bool {
    guard let chat = current else { return false }
    // Never persist a chat whose body was never successfully
    // fetched: the save would replace the stored history with
    // the placeholder (build 4, audit bug 1).
    guard currentBodyLoaded else { return false }
    do {
      let saved: ChatConversation
      if chat.isLocalOnly {
        saved = try await PCChatService.createChat(bases: settings.memoryBaseURLs, chat: chat)
      } else {
        saved = try await PCChatService.updateChat(bases: settings.memoryBaseURLs, chat: chat)
      }
      if current?.id == chat.id { current = saved }
      // Keep any outbox snapshot of this chat pointing at the
      // saved copy, so a queued message never duplicates the chat.
      var outboxChanged = false
      outbox = outbox.map { item in
        guard item.chat.id == chat.id else { return item }
        outboxChanged = true
        return OutboxItem(chat: saved, messageID: item.messageID)
      }
      if outboxChanged { saveOutbox() }
      upsertSummary(from: saved)
      if saveWasFailing {
        saveWasFailing = false
        Announce.post("Chat saved on the PC.")
      }
      return true
    } catch {
      statusMessage = "The PC did not answer, so this chat is not saved there yet. It will try again as you keep chatting."
      if !saveWasFailing {
        saveWasFailing = true
        Announce.post("This chat is not saved on the PC yet.")
      }
      return false
    }
  }

  private func upsertSummary(from chat: ChatConversation) {
    let summary = ChatSummary(
      id: chat.id, title: chat.title, model: chat.model,
      messageCount: chat.messages.count, created: chat.created, updated: chat.updated)
    if let index = summaries.firstIndex(where: { $0.id == chat.id }) {
      summaries[index] = summary
    } else {
      summaries.insert(summary, at: 0)
    }
    summaries = Self.sorted(summaries, pinned: pinnedIDs)
  }

  // MARK: - Model status, wake, pre-warm

  /// The awake-status line (feature 3): reads /api/ps and says, in
  /// plain words, whether the first reply will be instant or slow.
  /// In OpenRouter mode (build 3) there is no model to wake — the
  /// line says whether the key is in place instead.
  func refreshAwakeStatus() async {
    if settings.providerMode == .openRouter {
      modelAwakeText = settings.openRouterKeyPresent
        ? "OpenRouter answers. Chats are still saved on the PC."
        : "OpenRouter needs its key. Add it in Settings."
      return
    }
    do {
      let loaded = try await OllamaClient.loadedModels(bases: settings.ollamaBaseURLs)
      if loaded.contains(settings.model) {
        modelAwakeText = "Mimic is awake."
      } else if loaded.isEmpty {
        modelAwakeText = "Mimic is asleep. The first reply will take a little while."
      } else {
        modelAwakeText = "A different model is loaded on the PC. The first reply will take a little while."
      }
    } catch {
      modelAwakeText = "The PC did not answer."
    }
  }

  /// The Wake button (feature 5): loads the model now, so the next
  /// reply starts at once. Covers the hours after the PC's own
  /// warm-hours task stops (23:00).
  func wakeModel() {
    if settings.providerMode == .openRouter {
      Announce.post("There is nothing to wake. OpenRouter answers right away.")
      return
    }
    Task {
      do {
        try await OllamaClient.warmUp(bases: settings.ollamaBaseURLs, model: settings.model)
        Announce.post("Mimic is awake.")
        await refreshAwakeStatus()
      } catch {
        Announce.post("Mimic could not be woken. The PC did not answer.")
      }
    }
  }

  /// Pre-warm on open (feature 11): quietly loads the model while
  /// he is still typing his first message. Silent on failure.
  /// PC mode only — OpenRouter has nothing to warm.
  func prewarm() {
    guard settings.providerMode == .pc else { return }
    Task {
      try? await OllamaClient.warmUp(bases: settings.ollamaBaseURLs, model: settings.model)
    }
  }

  /// Refreshes the server-driven model list (feature 1). In
  /// OpenRouter mode (build 3) the list is OpenRouter's own,
  /// fetched with the saved key; without a key the picker keeps
  /// the current choice.
  func loadAvailableModels() async {
    switch settings.providerMode {
    case .pc:
      if let models = try? await OllamaClient.listModels(bases: settings.ollamaBaseURLs) {
        settings.availableModels = models
      }
    case .openRouter:
      guard let endpoint = settings.openRouterBaseURL,
        let key = settings.openRouterAPIKey,
        let models = try? await OpenRouterClient.listModels(endpoint: endpoint, apiKey: key)
      else { return }
      settings.availableOpenRouterModels = models
    }
  }

  /// After a key is saved in Settings, asks OpenRouter for its
  /// model list and reports whether the key was refused (build 4,
  /// audit design 17): a mistyped key used to stay silent until
  /// the first message failed. On success the picker is fed, as
  /// loadAvailableModels would do.
  func openRouterKeyWasRefused() async -> Bool {
    guard let endpoint = settings.openRouterBaseURL,
      let key = settings.openRouterAPIKey
    else { return false }
    do {
      let models = try await OpenRouterClient.listModels(endpoint: endpoint, apiKey: key)
      settings.availableOpenRouterModels = models
      return false
    } catch let error as OpenRouterClient.ClientError {
      if case .http(let code, _) = error {
        return code == 401 || code == 403
      }
      return false
    } catch {
      return false
    }
  }

  // MARK: - Housekeeping

  func renameCurrent(to newTitle: String) async {
    let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, var chat = current else { return }
    chat.title = trimmed
    current = chat
    autoTitlePending = false
    await persistCurrent()
    Announce.post("Chat renamed to \(trimmed).")
  }

  func deleteChat(id: String) async {
    speech.stop()
    if !id.hasPrefix("local-") {
      // Success is announced only when the PC confirms the
      // delete (build 4, audit bug 2): build 3 discarded the
      // result and announced "Chat deleted." even with the PC
      // off, and the chat reappeared on the next reload.
      let deleted = (try? await PCChatService.deleteChat(
        bases: settings.memoryBaseURLs, id: id)) ?? false
      guard deleted else {
        let note = "The chat was not deleted. The PC did not answer."
        statusMessage = note
        Announce.post(note)
        return
      }
    }
    summaries.removeAll { $0.id == id }
    searchResults?.removeAll { $0.id == id }
    if pinnedIDs.remove(id) != nil {
      UserDefaults.standard.set(Array(pinnedIDs), forKey: "chats.pinnedIDs")
    }
    outbox.removeAll { $0.chat.id == id }
    saveOutbox()
    if current?.id == id { current = nil }
    Announce.post("Chat deleted.")
  }

  /// Files a reply into the PC memory store. Returns whether the
  /// store kept it, so the button can say so plainly.
  func rememberThis(_ message: ChatMessage) async -> Bool {
    let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return false }
    let saved = await PCChatService.saveMemory(bases: settings.memoryBaseURLs, text: text)
    Announce.post(saved ? "Saved to memory on the PC." : "Memory was not saved. The PC did not answer.")
    return saved
  }

  /// Saves a reply as a note on the PC (feature 17, reply toolkit).
  func saveReplyAsNote(_ message: ChatMessage) async {
    let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return }
    let saved = await PCChatService.saveNote(bases: settings.memoryBaseURLs, text: text)
    Announce.post(saved ? "Reply saved as a note on the PC." : "The note was not saved. The PC did not answer.")
  }

  /// The conversation as one plain-text document, for export —
  /// cleaned like everything else he reads (audit finding 3).
  func exportText(for chat: ChatConversation) -> String {
    var lines: [String] = ["Doppelganger chat: \(chat.title)", ""]
    for message in chat.messages {
      if message.isSummary {
        lines.append("Earlier in this chat (summarized):")
        lines.append(TextClean.plain(message.content))
        lines.append("")
        continue
      }
      let speaker = message.role == "user" ? "You" : "Mimic"
      var body = TextClean.plain(message.content)
      if message.hasImage == true {
        let count = message.imageCount ?? 1
        let note = count == 1 ? "[Photo attached]" : "[\(count) photos attached]"
        body = body.isEmpty ? note : body + "\n" + note
      }
      if let name = message.attachmentName {
        body += "\n[Document attached: \(name)]"
      }
      lines.append("\(speaker):")
      lines.append(body)
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }

  static func plain(_ error: Error, mode: ChatProviderMode = .pc) -> String {
    if error is URLError {
      return mode == .openRouter
        ? "OpenRouter did not answer — check the connection."
        : "The PC did not answer — check it is on and reachable."
    }
    if let clientError = error as? OllamaClient.ClientError {
      switch clientError {
      case .badAddress: return "The PC address in Settings is not usable."
      case .http(let code): return "The PC answered with an error (\(code))."
      case .server(let message): return message
      }
    }
    if let routerError = error as? OpenRouterClient.ClientError {
      switch routerError {
      case .badAddress: return "The OpenRouter address in Settings is not usable."
      case .noKey: return "OpenRouter needs its key. Add it in Settings."
      case .http(let code, let message):
        if code == 401 {
          return "OpenRouter did not accept the key. Check the key in Settings."
        }
        if let message { return "OpenRouter said: \(message)" }
        return "OpenRouter answered with an error (\(code))."
      case .server(let message): return "OpenRouter said: \(message)"
      }
    }
    if let serviceError = error as? PCChatService.ServiceError {
      switch serviceError {
      case .badAddress: return "The PC address in Settings is not usable."
      case .http(let code): return "The PC answered with an error (\(code))."
      }
    }
    // The fallthrough is where novel failures land; it must not
    // blame the PC for an OpenRouter-mode failure (build 4,
    // audit bug 5).
    return mode == .openRouter
      ? "OpenRouter did not answer — check the connection and the key in Settings."
      : "Check the PC is on and on the same Tailscale network."
  }
}
