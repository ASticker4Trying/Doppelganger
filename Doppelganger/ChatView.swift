import PhotosUI
import SwiftUI
import UIKit

/// One open conversation. Every action is a labeled button; speech
/// stops the moment he does anything else (send, dictate, attach,
/// regenerate, leave), so read-aloud never talks over navigation.
struct ChatView: View {
  @EnvironmentObject private var store: ChatStore
  @EnvironmentObject private var speech: SpeechController
  @Environment(\.dismiss) private var dismiss

  @State private var composerText = ""
  @StateObject private var dictation = DictationController()
  @State private var dictationBase = ""
  @State private var photoItem: PhotosPickerItem?
  @State private var showingCamera = false
  @State private var showingRename = false
  @State private var renameText = ""
  @State private var sentenceTarget: ChatMessage?
  @State private var exportURL: URL?
  @FocusState private var composerFocused: Bool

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
      messagesArea
      if speech.isSpeaking {
        Button {
          speech.stop()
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
          if let exportURL {
            ShareLink(item: exportURL) {
              Label("Export chat as text", systemImage: "square.and.arrow.up")
            }
          }
          Button(role: .destructive) {
            if let chat {
              Task {
                await store.deleteChat(chat)
                dismiss()
              }
            }
          } label: {
            Label("Delete chat", systemImage: "trash")
          }
        } label: {
          Label("Chat options", systemImage: "ellipsis.circle")
        }
        .accessibilityLabel("Chat options")
      }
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
    .onChange(of: photoItem) { _, item in
      guard let item else { return }
      Task {
        if let data = try? await item.loadTransferable(type: Data.self),
          let image = UIImage(data: data)
        {
          attach(image: image)
        }
        photoItem = nil
      }
    }
    .onAppear { refreshExport() }
    .onChange(of: chat?.messages.count) { _, _ in refreshExport() }
    .onDisappear { speech.stop() }
  }

  // MARK: - Messages

  private var messagesArea: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 16) {
          ForEach(chat?.messages ?? []) { message in
            messageRow(message)
              .id(message.id)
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

  @ViewBuilder
  private func messageRow(_ message: ChatMessage) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(message.role == "user" ? "You" : "Mimic")
        .font(.caption)
        .fontWeight(.semibold)
        .foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
      if message.hasImage == true {
        Text("Photo attached.")
          .font(.callout)
          .foregroundStyle(.secondary)
      }
      if !message.content.isEmpty {
        Text(message.content)
          .textSelection(.enabled)
      } else if store.isGenerating && message.role == "assistant" {
        Text("…")
          .foregroundStyle(.secondary)
          .accessibilityHidden(true)
      }
      if message.role == "assistant" && !message.content.isEmpty {
        assistantActions(message)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  @ViewBuilder
  private func assistantActions(_ message: ChatMessage) -> some View {
    let isLast = chat?.messages.last?.id == message.id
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
        UIPasteboard.general.string = message.content
        Announce.post("Reply copied.")
      } label: {
        Label("Copy", systemImage: "doc.on.doc")
      }
      .accessibilityLabel("Copy this reply")
      Button {
        Task { _ = await store.rememberThis(message) }
      } label: {
        Label("Remember this", systemImage: "brain")
      }
      .accessibilityLabel("Remember this reply. Saves it to memory on the PC.")
      Button {
        speech.stop()
        sentenceTarget = message
      } label: {
        Label("By sentences", systemImage: "list.number")
      }
      .accessibilityLabel("Read this reply by sentences, for the braille display")
      if isLast && !store.isGenerating {
        Button {
          store.regenerate()
        } label: {
          Label("Regenerate", systemImage: "arrow.clockwise")
        }
        .accessibilityLabel("Regenerate this reply")
      }
    }
    .font(.callout)
    .buttonStyle(.borderless)
  }

  // MARK: - Composer

  private var composer: some View {
    VStack(spacing: 6) {
      if store.pendingImageData != nil {
        HStack {
          Text("Photo attached, ready to send.")
            .font(.callout)
          Spacer()
          Button("Remove photo") {
            store.pendingImageData = nil
          }
          .accessibilityLabel("Remove the attached photo")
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
          PhotosPicker(selection: $photoItem, matching: .images) {
            Text("Choose from library")
          }
        } label: {
          Image(systemName: "photo")
            .font(.title3)
            .padding(6)
        }
        .accessibilityLabel("Attach a photo for Mimic to look at")

        TextField("Message", text: $composerText, axis: .vertical)
          .lineLimit(1...5)
          .focused($composerFocused)
          .accessibilityLabel("Message")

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
          .disabled(composerText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && store.pendingImageData == nil)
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
    }
  }

  private func attach(image: UIImage) {
    guard let data = ImagePrep.jpegData(from: image) else {
      Announce.post("That photo could not be prepared.")
      return
    }
    store.pendingImageData = data
    Announce.post("Photo attached. Write a question, or just send.")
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

  private func refreshExport() {
    guard let chat else {
      exportURL = nil
      return
    }
    let text = store.exportText(for: chat)
    let safeTitle = chat.title
      .components(separatedBy: CharacterSet.alphanumerics.inverted)
      .joined(separator: "-")
    let name = (safeTitle.isEmpty ? "chat" : safeTitle) + ".txt"
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name)
    do {
      try text.write(to: url, atomically: true, encoding: .utf8)
      exportURL = url
    } catch {
      exportURL = nil
    }
  }
}

/// Downscales a photo for the model: at most 1024 pixels on the
/// long side, JPEG quality 0.8 — plenty for a label or a letter,
/// small enough to cross Tailscale quickly.
enum ImagePrep {
  static func jpegData(from image: UIImage) -> Data? {
    let maxDimension: CGFloat = 1024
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
