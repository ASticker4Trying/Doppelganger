import PDFKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// One open conversation. Every action is a labeled button; speech
/// stops the moment he does anything else (send, dictate, attach,
/// regenerate, leave), so read-aloud never talks over navigation.
///
/// Build 2: each message is ONE VoiceOver stop (audit finding 10)
/// — role, notes, and cleaned content combined, with the per-reply
/// actions in the element's custom actions; the visible buttons
/// stay for touch. Focus is directed on open and after a reply
/// (findings 7 and 8). Delete asks first (finding 1). Export is
/// generated on tap and always present (finding 19).
struct ChatView: View {
  @EnvironmentObject private var store: ChatStore
  @EnvironmentObject private var speech: SpeechController
  @Environment(\.dismiss) private var dismiss

  @State private var composerText = ""
  @StateObject private var dictation = DictationController()
  @State private var dictationBase = ""
  @State private var photoItems: [PhotosPickerItem] = []
  @State private var showingLibrary = false
  @State private var showingCamera = false
  @State private var showingImporter = false
  @State private var showingRename = false
  @State private var renameText = ""
  @State private var showingDeleteConfirm = false
  @State private var sentenceTarget: ChatMessage?
  @State private var sharePayload: SharePayload?
  @State private var exportFile: ExportFile?
  @State private var voicePhase: VoicePhase = .off
  @State private var didLandFocus = false
  @AccessibilityFocusState private var focus: FocusTarget?

  private enum VoicePhase {
    case off, listening, waiting, speaking
  }

  private enum FocusTarget: Hashable {
    case message(String)
    case composer
    case sendOrStop
  }

  private struct SharePayload: Identifiable {
    let id = UUID()
    let text: String
  }

  private struct ExportFile: Identifiable {
    let id = UUID()
    let url: URL
  }

  private var chat: ChatConversation? { store.current }

  var body: some View {
    VStack(spacing: 0) {
      if let status = store.statusMessage {
        Text(status)
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal)
          .padding(.vertical, 6)
          .accessibilityElement(children: .combine)
      }
      awakeLine
      messagesArea
      if voicePhase != .off {
        Button {
          stopVoiceLoop()
        } label: {
          Label("Stop voice conversation", systemImage: "stop.fill")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal)
        .padding(.vertical, 4)
        .accessibilityLabel("Stop voice conversation")
      }
      if speech.isSpeaking {
        Button {
          if voicePhase != .off {
            stopVoiceLoop()
          } else {
            speech.stop()
          }
        } label: {
          Label("Stop speaking", systemImage: "stop.fill")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
        .padding(.horizontal)
        .padding(.vertical, 4)
        .accessibilityLabel("Stop speaking")
      }
      composer
    }
    .navigationTitle(chat?.title ?? "Chat")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          Button {
            renameText = chat?.title ?? ""
            showingRename = true
          } label: {
            Label("Rename chat", systemImage: "pencil")
          }
          Button {
            exportChat()
          } label: {
            Label("Export chat as text", systemImage: "square.and.arrow.up")
          }
          Button {
            store.wakeModel()
          } label: {
            Label("Wake Mimic", systemImage: "sun.max")
          }
          if voicePhase == .off {
            Button {
              startVoiceLoop()
            } label: {
              Label("Start voice conversation", systemImage: "waveform")
            }
          } else {
            Button {
              stopVoiceLoop()
            } label: {
              Label("Stop voice conversation", systemImage: "waveform.slash")
            }
          }
          Button(role: .destructive) {
            showingDeleteConfirm = true
          } label: {
            Label("Delete chat", systemImage: "trash")
          }
        } label: {
          Label("Chat options", systemImage: "ellipsis.circle")
        }
        .accessibilityLabel("Chat options")
      }
    }
    .confirmationDialog(
      "Delete this chat?", isPresented: $showingDeleteConfirm, titleVisibility: .visible
    ) {
      Button("Delete chat", role: .destructive) {
        if let chat {
          Task {
            await store.deleteChat(id: chat.id)
            dismiss()
          }
        }
      }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("This removes “\(chat?.title ?? "this chat")” from the PC as well. It cannot be undone.")
    }
    .sheet(isPresented: $showingRename) {
      renameSheet
    }
    .sheet(isPresented: $showingCamera) {
      CameraPicker { image in
        if let image { attach(image: image) }
      }
      .ignoresSafeArea()
    }
    .sheet(item: $sentenceTarget) { message in
      SentenceReaderView(text: message.content)
    }
    .sheet(item: $sharePayload) { payload in
      ShareSheet(items: [payload.text])
    }
    .sheet(item: $exportFile) { file in
      ShareSheet(items: [file.url])
    }
    .photosPicker(
      isPresented: $showingLibrary,
      selection: $photoItems,
      maxSelectionCount: 4,
      matching: .images
    )
    .fileImporter(
      isPresented: $showingImporter,
      allowedContentTypes: [.pdf, .plainText, .text, .rtf]
    ) { result in
      handleDocument(result)
    }
    .onChange(of: photoItems) { _, items in
      guard !items.isEmpty else { return }
      Task {
        for item in items {
          if store.pendingImages.count >= 4 { break }
          if let data = try? await item.loadTransferable(type: Data.self),
            let image = UIImage(data: data)
          {
            attach(image: image, quiet: true)
          }
        }
        photoItems = []
        if !store.pendingImages.isEmpty {
          let count = store.pendingImages.count
          Announce.post(count == 1 ? "Photo attached." : "\(count) photos attached.")
        }
      }
    }
    .onAppear {
      speech.onSpeechFinished = {
        // The store's flag is the source of truth: a closure left
        // behind by a dismissed chat must never restart listening.
        guard store.voiceLoopActive, voicePhase == .speaking else { return }
        voicePhase = .waiting
        beginListening()
      }
      Task { await store.refreshAwakeStatus() }
      if !didLandFocus {
        didLandFocus = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
          if let last = chat?.messages.last {
            focus = .message(last.id)
          } else {
            focus = .composer
          }
        }
      }
    }
    .onChange(of: store.isGenerating) { _, generating in
      if !generating {
        // If his focus was resting on the composer controls when
        // the reply landed, move it to the reply instead of
        // letting it fall to the top of the screen (finding 8).
        if focus == .sendOrStop, let id = store.lastFinishedMessageID {
          focus = .message(id)
        }
        if voicePhase == .waiting {
          if speech.isSpeaking {
            voicePhase = .speaking
          } else {
            // The reply ended without speech — it failed. The
            // loop stops rather than listening into a dead end.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
              if voicePhase == .waiting, !speech.isSpeaking {
                stopVoiceLoop()
              }
            }
          }
        }
      }
    }
    .onChange(of: speech.isSpeaking) { _, speaking in
      if speaking, voicePhase == .waiting {
        voicePhase = .speaking
      }
    }
    .onDisappear {
      if voicePhase != .off {
        voicePhase = .off
        store.voiceLoopActive = false
        dictation.stop()
      }
      speech.stop()
    }
  }

  // MARK: - Awake line (feature 3)

  private var awakeLine: some View {
    HStack(spacing: 10) {
      if let text = store.modelAwakeText {
        Text(text)
          .font(.callout)
          .foregroundStyle(.secondary)
          .accessibilityElement(children: .combine)
      }
      Spacer()
      Button("Wake Mimic") {
        store.wakeModel()
      }
      .font(.callout)
      .accessibilityLabel("Wake Mimic")
    }
    .padding(.horizontal)
    .padding(.vertical, 4)
  }

  // MARK: - Messages

  private var messagesArea: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          if store.currentLoading {
            Text("Loading this chat from the PC…")
              .font(.callout)
              .foregroundStyle(.secondary)
              .accessibilityElement(children: .combine)
              .accessibilityLabel("Loading this chat from the PC")
          } else if (chat?.messages ?? []).isEmpty {
            Text("New chat. Type a message, dictate, or attach a photo.")
              .font(.callout)
              .foregroundStyle(.secondary)
              .accessibilityElement(children: .combine)
          }
          ForEach(chat?.messages ?? []) { message in
            if message.isSummary {
              summaryRow(message)
            } else {
              messageRow(message)
                .id(message.id)
            }
          }
          if store.isGenerating {
            Text("Mimic is replying…")
              .font(.callout)
              .foregroundStyle(.secondary)
              .accessibilityLabel("Mimic is replying")
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
      }
      .onChange(of: chat?.messages.count) { _, _ in
        scrollToBottom(proxy)
      }
      .onChange(of: store.isGenerating) { _, generating in
        if !generating { scrollToBottom(proxy) }
      }
      .onAppear { scrollToBottom(proxy) }
    }
  }

  private func scrollToBottom(_ proxy: ScrollViewProxy) {
    guard let last = chat?.messages.last else { return }
    withAnimation {
      proxy.scrollTo(last.id, anchor: .bottom)
    }
  }

  private func summaryRow(_ message: ChatMessage) -> some View {
    Text("Earlier conversation, summarized: \(TextClean.plain(message.content))")
      .font(.callout)
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private func messageRow(_ message: ChatMessage) -> some View {
    let cleaned = TextClean.plain(message.content)
    let isLast = chat?.messages.last?.id == message.id
    VStack(alignment: .leading, spacing: 6) {
      Text(message.role == "user" ? "You" : "Mimic")
        .font(.caption)
        .fontWeight(.semibold)
        .foregroundStyle(.secondary)
      if message.hasImage == true {
        Text((message.imageCount ?? 1) > 1 ? "\(message.imageCount ?? 1) photos attached." : "Photo attached.")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      if message.verbatimText == true {
        Text("Text read word for word.")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      if let name = message.attachmentName {
        Text("Document attached: \(name).")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      if message.quotedText != nil {
        Text("About an earlier reply.")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      if !cleaned.isEmpty {
        Text(cleaned)
          .textSelection(.enabled)
      } else if store.isGenerating && message.role == "assistant" {
        Text("…")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      if message.role == "assistant" && !message.content.isEmpty {
        assistantActions(message, cleaned: cleaned, isLast: isLast)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(rowLabel(for: message, cleaned: cleaned))
    .accessibilityFocused($focus, equals: .message(message.id))
    .accessibilityActions {
      if message.role == "assistant" && !message.content.isEmpty {
        if speech.speakingMessageID == message.id && speech.isSpeaking {
          Button("Stop speaking") { speech.stop() }
        } else {
          Button("Read aloud") { speech.speak(message.content, messageID: message.id) }
        }
        Button("Copy") {
          speech.stop()
          UIPasteboard.general.string = cleaned
          Announce.post("Reply copied.")
        }
        Button("Remember this") {
          speech.stop()
          Task { _ = await store.rememberThis(message) }
        }
        Button("Save as note") {
          speech.stop()
          Task { await store.saveReplyAsNote(message) }
        }
        Button("Share reply") {
          sharePayload = SharePayload(text: cleaned)
        }
        Button("Quote and ask") {
          store.pendingQuote = message.content
          Announce.post("Quote attached. Write your question, then send.")
        }
        Button("By sentences") {
          speech.stop()
          sentenceTarget = message
        }
        if isLast && !store.isGenerating {
          Button("Say it shorter") { store.shortenLastReply() }
          Button("Regenerate") { store.regenerate() }
        }
      } else if message.role == "user" && !cleaned.isEmpty {
        Button("Copy") {
          UIPasteboard.general.string = cleaned
          Announce.post("Message copied.")
        }
      }
    }
  }

  private func rowLabel(for message: ChatMessage, cleaned: String) -> String {
    var parts: [String] = []
    if message.role == "user" {
      parts.append("You said")
      if message.hasImage == true {
        parts.append((message.imageCount ?? 1) > 1 ? "\(message.imageCount ?? 1) photos attached" : "Photo attached")
      }
      if message.verbatimText == true { parts.append("Text read word for word") }
      if let name = message.attachmentName { parts.append("Document attached: \(name)") }
      if message.quotedText != nil { parts.append("About an earlier reply") }
    } else {
      parts.append("Mimic said")
    }
    if !cleaned.isEmpty { parts.append(cleaned) }
    return parts.joined(separator: ". ")
  }

  @ViewBuilder
  private func assistantActions(_ message: ChatMessage, cleaned: String, isLast: Bool) -> some View {
    HStack(spacing: 12) {
      if speech.speakingMessageID == message.id && speech.isSpeaking {
        Button {
          speech.stop()
        } label: {
          Label("Stop speaking", systemImage: "stop.fill")
        }
        .accessibilityLabel("Stop speaking")
      } else {
        Button {
          speech.speak(message.content, messageID: message.id)
        } label: {
          Label("Read aloud", systemImage: "speaker.wave.2")
        }
        .accessibilityLabel("Read this reply aloud")
      }
      Button {
        speech.stop()
        UIPasteboard.general.string = cleaned
        Announce.post("Reply copied.")
      } label: {
        Label("Copy", systemImage: "doc.on.doc")
      }
      .accessibilityLabel("Copy this reply")
      Button {
        speech.stop()
        Task { _ = await store.rememberThis(message) }
      } label: {
        Label("Remember this", systemImage: "brain")
      }
      .accessibilityLabel("Remember this")
      .accessibilityHint("Saves it to memory on the PC.")
      Menu {
        Button {
          speech.stop()
          Task { await store.saveReplyAsNote(message) }
        } label: {
          Label("Save as note", systemImage: "note.text")
        }
        Button {
          sharePayload = SharePayload(text: cleaned)
        } label: {
          Label("Share reply", systemImage: "square.and.arrow.up")
        }
        Button {
          store.pendingQuote = message.content
          Announce.post("Quote attached. Write your question, then send.")
        } label: {
          Label("Quote and ask", systemImage: "quote.bubble")
        }
        Button {
          speech.stop()
          sentenceTarget = message
        } label: {
          Label("By sentences", systemImage: "list.number")
        }
        if isLast && !store.isGenerating {
          Button {
            store.shortenLastReply()
          } label: {
            Label("Say it shorter", systemImage: "text.badge.minus")
          }
          Button {
            store.regenerate()
          } label: {
            Label("Regenerate", systemImage: "arrow.clockwise")
          }
        }
      } label: {
        Label("More actions", systemImage: "ellipsis.circle")
      }
      .accessibilityLabel("More actions for this reply")
    }
    .font(.callout)
    .buttonStyle(.borderless)
  }

  // MARK: - Composer

  private var composer: some View {
    VStack(spacing: 6) {
      if !store.pendingImages.isEmpty {
        HStack {
          Text(store.pendingImages.count == 1
            ? "Photo attached, ready to send."
            : "\(store.pendingImages.count) photos attached, ready to send.")
            .font(.callout)
          Spacer()
          Button("Remove photos") {
            store.pendingImages = []
          }
          .accessibilityLabel("Remove the attached photos")
        }
        .padding(.horizontal)
      }
      if store.verbatimPhoto && !store.pendingImages.isEmpty {
        Text("Photo text will be read word for word.")
          .font(.callout)
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal)
          .accessibilityElement(children: .combine)
      }
      if let name = store.pendingDocumentName {
        HStack {
          Text("Document attached: \(name).")
            .font(.callout)
          Spacer()
          Button("Remove document") {
            store.pendingDocumentName = nil
            store.pendingDocumentText = nil
          }
          .accessibilityLabel("Remove the attached document")
        }
        .padding(.horizontal)
      }
      if store.pendingQuote != nil {
        HStack {
          Text("Quote attached.")
            .font(.callout)
          Spacer()
          Button("Remove quote") {
            store.pendingQuote = nil
          }
          .accessibilityLabel("Remove the attached quote")
        }
        .padding(.horizontal)
      }
      HStack(alignment: .bottom, spacing: 8) {
        Menu {
          Button {
            speech.stop()
            showingCamera = true
          } label: {
            Label("Take photo", systemImage: "camera")
          }
          Button {
            speech.stop()
            showingLibrary = true
          } label: {
            Label("Choose from library", systemImage: "photo.on.rectangle")
          }
          Button {
            speech.stop()
            showingImporter = true
          } label: {
            Label("Attach a document", systemImage: "doc.badge.plus")
          }
          Button {
            store.verbatimPhoto.toggle()
            Announce.post(store.verbatimPhoto
              ? "Word-for-word photo text is on."
              : "Word-for-word photo text is off.")
          } label: {
            Label(
              store.verbatimPhoto
                ? "Turn off word-for-word photo text"
                : "Turn on word-for-word photo text",
              systemImage: "text.viewfinder")
          }
        } label: {
          Image(systemName: "photo")
            .font(.title3)
            .padding(6)
        }
        .accessibilityLabel("Attach a photo or a document")

        TextField("Message", text: $composerText, axis: .vertical)
          .lineLimit(1...5)
          .accessibilityLabel("Message")
          .accessibilityFocused($focus, equals: .composer)

        Button {
          toggleDictation()
        } label: {
          Image(systemName: dictation.isListening ? "mic.fill" : "mic")
            .font(.title3)
            .padding(6)
        }
        .accessibilityLabel(dictation.isListening ? "Stop dictation" : "Dictate message")

        if store.isGenerating {
          Button {
            store.stopGenerating()
          } label: {
            Image(systemName: "stop.circle.fill")
              .font(.title3)
              .padding(6)
          }
          .accessibilityLabel("Stop")
          .accessibilityFocused($focus, equals: .sendOrStop)
        } else {
          Button {
            let text = composerText
            composerText = ""
            store.send(text: text)
          } label: {
            Image(systemName: "arrow.up.circle.fill")
              .font(.title3)
              .padding(6)
          }
          .accessibilityLabel("Send message")
          .accessibilityFocused($focus, equals: .sendOrStop)
          .disabled(
            store.currentLoading
              || (composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && store.pendingImages.isEmpty && store.pendingDocumentText == nil))
        }
      }
      .padding(.horizontal)
      .padding(.vertical, 6)
    }
    .background(.bar)
  }

  private func toggleDictation() {
    speech.stop()
    if dictation.isListening {
      dictation.stop()
      return
    }
    Task {
      let allowed = await DictationController.requestPermissions()
      guard allowed else {
        Announce.post("Dictation needs microphone and speech recognition permission.")
        return
      }
      dictationBase = composerText
      dictation.onPartial = { text in
        composerText = dictationBase.isEmpty ? text : dictationBase + " " + text
      }
      dictation.onFinal = { text in
        composerText = dictationBase.isEmpty ? text : dictationBase + " " + text
        Announce.post("Dictation finished. Review the message, then send.")
      }
      dictation.onError = { message in
        Announce.post(message)
      }
      dictation.start()
      Announce.post("Dictation started.")
    }
  }

  // MARK: - Voice conversation loop (feature 7)

  private func startVoiceLoop() {
    speech.stop()
    store.voiceLoopActive = true
    voicePhase = .waiting
    Announce.post("Voice conversation started.")
    beginListening()
  }

  private func stopVoiceLoop() {
    voicePhase = .off
    store.voiceLoopActive = false
    dictation.stop()
    speech.stop()
    Announce.post("Voice conversation stopped.")
  }

  private func beginListening() {
    guard voicePhase != .off else { return }
    Task {
      let allowed = await DictationController.requestPermissions()
      guard allowed else {
        Announce.post("Dictation needs microphone and speech recognition permission.")
        stopVoiceLoop()
        return
      }
      guard voicePhase != .off, store.voiceLoopActive else { return }
      dictationBase = ""
      dictation.onPartial = { text in
        composerText = text
      }
      dictation.onFinal = { text in
        composerText = ""
        voicePhase = .waiting
        store.send(text: text)
      }
      dictation.onError = { message in
        Announce.post(message)
      }
      dictation.start()
      voicePhase = .listening
      Announce.post("Listening. Speak your message.")
    }
  }

  // MARK: - Attachments

  private func attach(image: UIImage, quiet: Bool = false) {
    guard store.pendingImages.count < 4 else {
      Announce.post("Four photos is the most one message can carry.")
      return
    }
    guard let data = ImagePrep.jpegData(from: image, forText: store.verbatimPhoto) else {
      Announce.post("That photo could not be prepared.")
      return
    }
    store.pendingImages.append(data)
    if !quiet {
      Announce.post("Photo attached. Write a question, or just send.")
    }
  }

  private func handleDocument(_ result: Result<URL, Error>) {
    guard case .success(let url) = result else { return }
    Task {
      let extracted = await DocumentText.extract(from: url)
      if let extracted {
        store.pendingDocumentName = extracted.name
        store.pendingDocumentText = extracted.text
        Announce.post("Document attached: \(extracted.name). Ask a question, or just send.")
      } else {
        Announce.post("That document could not be read.")
      }
    }
  }

  // MARK: - Rename and export

  private var renameSheet: some View {
    NavigationStack {
      Form {
        TextField("Chat name", text: $renameText)
          .accessibilityLabel("Chat name")
      }
      .navigationTitle("Rename chat")
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("Cancel") { showingRename = false }
        }
        ToolbarItem(placement: .confirmationAction) {
          Button("Save") {
            let name = renameText
            showingRename = false
            Task { await store.renameCurrent(to: name) }
          }
        }
      }
    }
  }

  /// Export is generated on tap (audit finding 19): the menu item
  /// is always there, and a failure is announced instead of the
  /// item silently vanishing.
  private func exportChat() {
    guard let chat else { return }
    let text = store.exportText(for: chat)
    let safeTitle = chat.title
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .joined(separator: "-")
    let name = (safeTitle.isEmpty ? "chat" : safeTitle) + ".txt"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    do {
      try text.write(to: url, atomically: true, encoding: .utf8)
      exportFile = ExportFile(url: url)
    } catch {
      Announce.post("Export failed. The file could not be written.")
    }
  }
}

/// Downscales a photo for the model. Snapshots cross Tailscale
/// quickly at 1024 pixels on the long side; text-intent photos
/// (audit finding 16 — letters, labels, anything he needs read)
/// get 2048, because the 4B needs pixels per character more than
/// it needs a small payload.
enum ImagePrep {
  static func jpegData(from image: UIImage, forText: Bool = false) -> Data? {
    let maxDimension: CGFloat = forText ? 2048 : 1024
    let size = image.size
    let longest = max(size.width, size.height)
    var scaled = image
    if longest > maxDimension {
      let scale = maxDimension / longest
      let newSize = CGSize(width: size.width * scale, height: size.height * scale)
      let renderer = UIGraphicsImageRenderer(size: newSize)
      scaled = renderer.image { _ in
        image.draw(in: CGRect(origin: .zero, size: newSize))
      }
    }
    return scaled.jpegData(compressionQuality: 0.8)
  }
}

/// Text extraction for document attach (feature 8): PDFs through
/// PDFKit, everything else as plain text. Capped so one huge
/// document cannot swamp the chat or the store's request limit.
enum DocumentText {
  static func extract(from url: URL) async -> (name: String, text: String)? {
    let scoped = url.startAccessingSecurityScopedResource()
    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
    let name = url.lastPathComponent
    var text: String?
    if url.pathExtension.lowercased() == "pdf" {
      if let document = PDFDocument(url: url) {
        var pages: [String] = []
        for index in 0..<document.pageCount {
          if let page = document.page(at: index)?.string {
            pages.append(page)
          }
        }
        text = pages.joined(separator: "\n")
      }
    } else {
      text = (try? String(contentsOf: url, encoding: .utf8))
        ?? (try? String(contentsOf: url, encoding: .utf16))
    }
    guard var trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty
    else { return nil }
    if trimmed.count > 60_000 {
      trimmed = String(trimmed.prefix(60_000))
        + "\n[The rest of the document was left off — it was too long.]"
    }
    return (name, trimmed)
  }
}

/// A plain share sheet, for reply shares and the export file.
struct ShareSheet: UIViewControllerRepresentable {
  let items: [Any]

  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: items, applicationActivities: nil)
  }

  func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

/// The camera, wrapped for SwiftUI. A plain
/// UIImagePickerController: the system camera is already
/// VoiceOver-navigable.
struct CameraPicker: UIViewControllerRepresentable {
  let onPick: (UIImage?) -> Void
  @Environment(\.dismiss) private var dismiss

  func makeUIViewController(context: Context) -> UIImagePickerController {
    let picker = UIImagePickerController()
    picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

  func makeCoordinator() -> Coordinator {
    Coordinator(onPick: onPick, dismiss: { dismiss() })
  }

  final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
    let onPick: (UIImage?) -> Void
    let dismiss: () -> Void

    init(onPick: @escaping (UIImage?) -> Void, dismiss: @escaping () -> Void) {
      self.onPick = onPick
      self.dismiss = dismiss
    }

    func imagePickerController(_ picker: UIImagePickerController, didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
      onPick(info[.originalImage] as? UIImage)
      dismiss()
    }

    func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
      onPick(nil)
      dismiss()
    }
  }
}
