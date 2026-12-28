import Foundation

/// Owns the chat list, the open conversation, and generation.
/// Chats live on the PC (Kita's amendment): every mutation is saved
/// to the memory store's /chats collection. When the PC does not
/// answer, the chat is kept locally for the session and the status
/// line says so plainly — nothing pretends to be saved that is not.
@MainActor
final class ChatStore: ObservableObject {
  enum ListState: Equatable {
    case idle
    case loading
    case loaded
    case failed(String)
  }

  @Published var chats: [ChatConversation] = []
  @Published var listState: ListState = .idle
  @Published var current: ChatConversation?
  @Published var isGenerating = false
  /// Plain-language status shown at the top of the open chat:
  /// save failures, stopped replies, unreachable PC.
  @Published var statusMessage: String?
  /// A photo waiting to ride along with the next message.
  @Published var pendingImageData: Data?
  @Published var searchResults: [ChatConversation]?

  let settings: SettingsStore
  let speech: SpeechController

  private var generationTask: Task<Void, Never>?
  /// Memories pulled for the open chat, fetched once, at its first
  /// exchange, and folded into the system prompt from then on.
  private var contextMemories: [String] = []
  private var contextFetched = false

  init() {
    self.settings = SettingsStore()
    self.speech = SpeechController()
  }

  // MARK: - List

  func loadChats() async {
    listState = .loading
    do {
      chats = try await PCChatService.listChats(base: settings.memoryBaseURL)
      listState = .loaded
    } catch {
      listState = .failed("Chats could not be loaded. The PC did not answer — check it is on, then try again.")
    }
  }

  func search(query: String) async {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else {
      searchResults = nil
      return
    }
    do {
      searchResults = try await PCChatService.searchChats(base: settings.memoryBaseURL, query: trimmed)
    } catch {
      searchResults = []
      statusMessage = "Search did not run. The PC did not answer."
    }
  }

  func clearSearch() {
    searchResults = nil
  }

  // MARK: - Opening and starting chats

  func startNewChat() {
    speech.stop()
    generationTask?.cancel()
    isGenerating = false
    current = ChatConversation(title: "New chat", model: settings.model)
    contextMemories = []
    contextFetched = false
    statusMessage = nil
    pendingImageData = nil
  }

  func openChat(_ chat: ChatConversation) async {
    speech.stop()
    generationTask?.cancel()
    isGenerating = false
    statusMessage = nil
    pendingImageData = nil
    contextMemories = []
    // A stored chat's context was set when it began; new exchanges
    // in it fetch fresh context on their first send.
    contextFetched = false
    current = chat
    guard !chat.isLocalOnly else { return }
    // Refresh from the store so two devices never show a stale copy.
    if let fresh = try? await PCChatService.getChat(base: settings.memoryBaseURL, id: chat.id) {
      current = fresh
    }
  }

  // MARK: - Sending

  var canSend: Bool { current != nil && !isGenerating }

  func send(text: String) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty || pendingImageData != nil else { return }
    guard !isGenerating else { return }
    speech.stop()
    let imageData = pendingImageData
    if current == nil { startNewChat() }
    guard var chat = current else { return }
    pendingImageData = nil
    let userMessage = ChatMessage(
      role: "user",
      content: trimmed,
      hasImage: imageData != nil ? true : nil
    )
    let isFirstUserMessage = !chat.messages.contains { $0.role == "user" }
    chat.messages.append(userMessage)
    if isFirstUserMessage {
      chat.title = trimmed.isEmpty ? "Photo question" : String(trimmed.prefix(60))
    }
    chat.model = settings.model
    current = chat
    generateReply(imageData: imageData)
  }

  func stopGenerating() {
    generationTask?.cancel()
  }

  func regenerate() {
    guard !isGenerating, var chat = current else { return }
    guard let last = chat.messages.last, last.role == "assistant" else { return }
    speech.stop()
    chat.messages.removeLast()
    current = chat
    generateReply(imageData: nil)
  }

  private func generateReply(imageData: Data?) {
    guard let chat = current else { return }
    isGenerating = true
    statusMessage = nil
    var working = chat
    let placeholder = ChatMessage(role: "assistant", content: "")
    working.messages.append(placeholder)
    current = working
    let placeholderID = placeholder.id
    let history = Array(working.messages.dropLast())
    let lastUserID = history.last { $0.role == "user" }?.id

    generationTask = Task { [weak self] in
      guard let self else { return }
      // Standing instructions first, then — once per chat, at its
      // first exchange — the memories the PC store picks for the
      // opening question.
      var systemParts: [String] = []
      let instructions = self.settings.standingInstructions.trimmingCharacters(in: .whitespacesAndNewlines)
      if !instructions.isEmpty { systemParts.append(instructions) }
      if !self.contextFetched {
        let opening = history.last { $0.role == "user" }?.content ?? ""
        self.contextMemories = await PCChatService.contextMemories(
          base: self.settings.memoryBaseURL, question: opening)
        self.contextFetched = true
      }
      if !self.contextMemories.isEmpty {
        let bullets = self.contextMemories.map { "- " + $0 }.joined(separator: "\n")
        systemParts.append("Things you remember about the person you are talking with:\n" + bullets)
      }
      var outgoing: [OllamaClient.OutgoingMessage] = []
      if !systemParts.isEmpty {
        outgoing.append(.init(role: "system", content: systemParts.joined(separator: "\n\n"), imageBase64: nil))
      }
      for message in history {
        let image = (message.id == lastUserID && imageData != nil)
          ? imageData!.base64EncodedString() : nil
        outgoing.append(.init(role: message.role, content: message.content, imageBase64: image))
      }
      do {
        let full = try await OllamaClient.streamChat(
          base: self.settings.ollamaBaseURL,
          model: self.settings.model,
          messages: outgoing
        ) { piece in
          Task { @MainActor [weak self] in
            self?.appendToMessage(id: placeholderID, piece: piece)
          }
        }
        self.finishGeneration(placeholderID: placeholderID, finalText: full, outcome: .success)
      } catch is CancellationError {
        self.finishGeneration(placeholderID: placeholderID, finalText: nil, outcome: .cancelled)
      } catch {
        self.finishGeneration(placeholderID: placeholderID, finalText: nil, outcome: .failed(error))
      }
    }
  }

  private enum GenerationOutcome {
    case success
    case cancelled
    case failed(Error)
  }

  private func finishGeneration(placeholderID: String, finalText: String?, outcome: GenerationOutcome) {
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
      Announce.post("Reply finished.")
      if settings.autoReadAloud, !chat.messages[index].content.isEmpty {
        speech.speak(chat.messages[index].content, messageID: placeholderID)
      }
    case .cancelled:
      if partial.isEmpty {
        chat.messages.remove(at: index)
      }
      current = chat
      statusMessage = "Reply stopped."
      Announce.post("Reply stopped.")
    case .failed(let error):
      if partial.isEmpty {
        chat.messages.remove(at: index)
        statusMessage = "The reply did not arrive. \(Self.plain(error))"
      } else {
        statusMessage = "The reply stopped early. \(Self.plain(error))"
      }
      current = chat
      Announce.post("The reply did not arrive.")
    }
    Task { await self.persistCurrent() }
  }

  private func appendToMessage(id: String, piece: String) {
    guard var chat = current,
      let index = chat.messages.firstIndex(where: { $0.id == id })
    else { return }
    chat.messages[index].content += piece
    current = chat
  }

  // MARK: - Saving

  /// Saves the open chat to the PC, adopting the store's id and
  /// stamps. Failure is reported on the status line, never hidden.
  func persistCurrent() async {
    guard let chat = current else { return }
    do {
      let saved: ChatConversation
      if chat.isLocalOnly {
        saved = try await PCChatService.createChat(base: settings.memoryBaseURL, chat: chat)
      } else {
        saved = try await PCChatService.updateChat(base: settings.memoryBaseURL, chat: chat)
      }
      if current?.id == chat.id { current = saved }
      if let listIndex = chats.firstIndex(where: { $0.id == chat.id || $0.id == saved.id }) {
        chats[listIndex] = saved
      } else {
        chats.insert(saved, at: 0)
      }
    } catch {
      statusMessage = "The PC did not answer, so this chat is not saved there yet. It will try again as you keep chatting."
    }
  }

  // MARK: - Housekeeping

  func renameCurrent(to newTitle: String) async {
    let trimmed = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, var chat = current else { return }
    chat.title = trimmed
    current = chat
    await persistCurrent()
    Announce.post("Chat renamed to \(trimmed).")
  }

  func deleteChat(_ chat: ChatConversation) async {
    speech.stop()
    if !chat.isLocalOnly {
      _ = try? await PCChatService.deleteChat(base: settings.memoryBaseURL, id: chat.id)
    }
    chats.removeAll { $0.id == chat.id }
    searchResults?.removeAll { $0.id == chat.id }
    if current?.id == chat.id { current = nil }
    Announce.post("Chat deleted.")
  }

  /// Files a reply into the PC memory store. Returns whether the
  /// store kept it, so the button can say so plainly.
  func rememberThis(_ message: ChatMessage) async -> Bool {
    let text = message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return false }
    let saved = await PCChatService.saveMemory(base: settings.memoryBaseURL, text: text)
    Announce.post(saved ? "Saved to memory on the PC." : "Memory was not saved. The PC did not answer.")
    return saved
  }

  /// The conversation as one plain-text document, for export.
  func exportText(for chat: ChatConversation) -> String {
    var lines: [String] = ["Doppelganger chat: \(chat.title)", ""]
    for message in chat.messages {
      let speaker = message.role == "user" ? "You" : "Mimic"
      var body = message.content
      if message.hasImage == true {
        body = body.isEmpty ? "[Photo attached]" : body + "\n[Photo attached]"
      }
      lines.append("\(speaker):")
      lines.append(body)
      lines.append("")
    }
    return lines.joined(separator: "\n")
  }

  static func plain(_ error: Error) -> String {
    if let clientError = error as? OllamaClient.ClientError {
      switch clientError {
      case .badAddress: return "The PC address in Settings is not usable."
      case .http(let code): return "The PC answered with an error (\(code))."
      case .server(let message): return message
      }
    }
    if let serviceError = error as? PCChatService.ServiceError {
      switch serviceError {
      case .badAddress: return "The PC address in Settings is not usable."
      case .http(let code): return "The PC answered with an error (\(code))."
      }
    }
    return "Check the PC is on and on the same Tailscale network."
  }
}
