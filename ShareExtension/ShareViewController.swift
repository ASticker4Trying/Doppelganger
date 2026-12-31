import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Share-sheet in (build 2 feature 12): from any app's share
/// sheet, send a photo, a page link, or text to Doppelganger. The
/// extension asks the model on the PC for a reply and files the
/// whole exchange as a new chat in the PC store, where the app
/// picks it up in its list.
///
/// The extension has its own sandbox, so it keeps its own copy of
/// the PC address — pre-filled with the same Tailscale address the
/// app uses, editable here if it ever changes. No App Group is
/// needed because the PC store is the meeting point.
final class ShareViewController: UIViewController {
  override func viewDidLoad() {
    super.viewDidLoad()
    let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
    let root = ShareView(items: items) { [weak self] in
      self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    } onCancel: { [weak self] in
      let error = NSError(domain: "com.kita.doppelganger.share", code: 0, userInfo: nil)
      self?.extensionContext?.cancelRequest(withError: error)
    }
    let host = UIHostingController(rootView: root)
    addChild(host)
    host.view.frame = view.bounds
    host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.addSubview(host.view)
    host.didMove(toParent: self)
  }
}

private struct ShareView: View {
  let items: [NSExtensionItem]
  let onDone: () -> Void
  let onCancel: () -> Void

  @State private var sharedText: String?
  @State private var sharedURL: String?
  @State private var images: [Data] = []
  @State private var didLoad = false
  @State private var question = ""
  @State private var address: String =
    UserDefaults.standard.string(forKey: "share.pcAddress") ?? "http://100.75.74.122:11434"
  @State private var model: String =
    UserDefaults.standard.string(forKey: "share.model") ?? SettingsStore.defaultModel
  @State private var status: String?
  @State private var isWorking = false
  @State private var didSave = false

  private var sharedSummary: String {
    if !images.isEmpty {
      return images.count == 1 ? "One photo." : "\(images.count) photos."
    }
    if let sharedURL { return "A link: \(sharedURL)" }
    if let sharedText {
      return "Text: \(String(sharedText.prefix(120)))"
    }
    return didLoad ? "Nothing readable was shared." : "Loading what you shared…"
  }

  private var canSend: Bool {
    !images.isEmpty || sharedText != nil || sharedURL != nil
  }

  var body: some View {
    NavigationStack {
      Form {
        Section {
          Text(sharedSummary)
            .accessibilityElement(children: .combine)
        } header: {
          Text("What you shared")
        }
        Section {
          TextField("Ask about this (optional)", text: $question, axis: .vertical)
            .lineLimit(1...4)
            .accessibilityLabel("Ask about this")
        } header: {
          Text("Your question")
        }
        Section {
          TextField("PC address", text: $address)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .keyboardType(.URL)
            .accessibilityLabel("PC address")
          TextField("Model", text: $model)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel("Model")
        } header: {
          Text("Your PC")
        } footer: {
          Text("The share sheet keeps its own PC address and model — the Doppelganger app's settings don't apply here, and shares always go to the PC, even if the app is set to OpenRouter. The chat is saved on the PC.")
        }
        if let status {
          Section {
            Text(status)
              .accessibilityElement(children: .combine)
          }
        }
        Section {
          if didSave {
            Button("Done") { onDone() }
              .accessibilityLabel("Done")
          } else {
            Button {
              Task { await send() }
            } label: {
              Text(isWorking ? "Sending…" : "Send to Doppelganger")
            }
            .disabled(isWorking || !canSend)
            .accessibilityLabel("Send to Doppelganger")
          }
          Button("Cancel", role: .cancel) { onCancel() }
        }
      }
      .navigationTitle("Doppelganger")
      .navigationBarTitleDisplayMode(.inline)
      .task { await loadAttachments() }
    }
  }

  // MARK: - Attachments

  private func loadAttachments() async {
    guard !didLoad else { return }
    didLoad = true
    for item in items {
      for provider in item.attachments ?? [] {
        if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
          if let image = await loadImage(provider), images.count < 4 {
            images.append(image)
          }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
          if sharedURL == nil,
            let url = await loadValue(provider, type: UTType.url.identifier) as? URL
          {
            sharedURL = url.absoluteString
          }
        } else if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
          if sharedText == nil,
            let text = await loadValue(provider, type: UTType.plainText.identifier) as? String
          {
            sharedText = text
          }
        }
      }
      if sharedText == nil, let attributed = item.attributedContentText, attributed.length > 0 {
        // Some apps put their text here instead of an attachment.
        sharedText = attributed.string
      }
    }
  }

  private func loadValue(_ provider: NSItemProvider, type: String) async -> Any? {
    await withCheckedContinuation { continuation in
      provider.loadItem(forTypeIdentifier: type, options: nil) { value, _ in
        continuation.resume(returning: value)
      }
    }
  }

  private func loadImage(_ provider: NSItemProvider) async -> Data? {
    let value = await loadValue(provider, type: UTType.image.identifier)
    let image: UIImage?
    switch value {
    case let uiImage as UIImage:
      image = uiImage
    case let data as Data:
      image = UIImage(data: data)
    case let url as URL:
      image = (try? Data(contentsOf: url)).flatMap { UIImage(data: $0) }
    default:
      image = nil
    }
    guard let image else { return nil }
    return ShareImagePrep.jpegData(from: image)
  }

  // MARK: - Send

  private func send() async {
    isWorking = true
    status = "Sending to Doppelganger…"
    UserDefaults.standard.set(address, forKey: "share.pcAddress")
    UserDefaults.standard.set(model, forKey: "share.model")
    guard let ollama = SettingsStore.normalizedBase(address),
      let memory = SettingsStore.memoryBase(from: ollama)
    else {
      status = "That PC address is not usable."
      announceStatus()
      isWorking = false
      return
    }
    let trimmedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
    var messages: [ChatMessage] = []
    var title = "Shared"
    do {
      if !images.isEmpty {
        let prompt = trimmedQuestion.isEmpty
          ? "Describe this photo, and read any text in it."
          : trimmedQuestion
        messages.append(
          ChatMessage(role: "user", content: prompt, hasImage: true, imageCount: images.count))
        title = String(prompt.prefix(60))
        let reply = try await OllamaClient.streamChat(
          bases: [ollama],
          model: model,
          messages: [.init(role: "user", content: prompt, images: images.map { $0.base64EncodedString() })],
          numCtx: 4096
        ) { _ in }
        messages.append(ChatMessage(role: "assistant", content: reply))
      } else if let content = sharedURL ?? sharedText {
        let userText = trimmedQuestion.isEmpty ? content : trimmedQuestion + "\n\n" + content
        messages.append(ChatMessage(role: "user", content: userText))
        title = String((trimmedQuestion.isEmpty ? content : trimmedQuestion).prefix(60))
        // A reply is best-effort here: the shared content is filed
        // either way, and Doppelganger can answer in the chat.
        let reply = try? await OllamaClient.streamChat(
          bases: [ollama],
          model: model,
          messages: [.init(role: "user", content: userText)],
          numCtx: 4096,
          onToken: { _ in }
        )
        if let reply {
          messages.append(ChatMessage(role: "assistant", content: reply))
        }
      }
      let chat = ChatConversation(title: title, model: model, messages: messages)
      _ = try await PCChatService.createChat(bases: [memory], chat: chat)
      status = "Saved to Doppelganger. Open the app and it is in your chats."
      didSave = true
      announceStatus()
    } catch {
      status = "It did not reach the PC. Check the address, and that the PC is on."
      announceStatus()
    }
    isWorking = false
  }

  /// Status changes are announced, not just written (build 4,
  /// audit finding 13): in a share sheet he should not have to
  /// hunt by swipe to learn whether the send landed. The app's
  /// Announcer is not among the extension's sources, so this is
  /// the same one-line post, kept locally.
  private func announceStatus() {
    guard let status else { return }
    UIAccessibility.post(notification: .announcement, argument: status)
  }
}

/// Photo downscale for the extension: 2048 on the long side,
/// because shared photos are so often text he needs read.
private enum ShareImagePrep {
  static func jpegData(from image: UIImage) -> Data? {
    let maxDimension: CGFloat = 2048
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
