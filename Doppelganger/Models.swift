import Foundation

/// One message in a stored chat. The shape matches the PC memory
/// store's /chats collection: role and content are the record; the
/// store keeps any extra fields verbatim, so the app also keeps a
/// local id and a note of whether a photo rode along (the photo
/// itself is sent to the model, never stored — megabytes of base64
/// do not belong in the chat log).
///
/// Build 2 fields: `kind` marks the rolling-summary message
/// ("summary"); `attachmentName`/`attachmentText` carry an attached
/// document's extracted text; `imageCount` counts attached photos;
/// `verbatimText` marks a word-for-word photo read; `quotedText`
/// holds a reply this message is asking about.
struct ChatMessage: Codable, Identifiable, Equatable {
  var id: String
  let role: String  // "user", "assistant", or "system" (the summary)
  var content: String
  var created: String?
  var hasImage: Bool?
  var kind: String?
  var imageCount: Int?
  var attachmentName: String?
  var attachmentText: String?
  var verbatimText: Bool?
  var quotedText: String?

  init(
    role: String,
    content: String,
    hasImage: Bool? = nil,
    kind: String? = nil,
    imageCount: Int? = nil,
    attachmentName: String? = nil,
    attachmentText: String? = nil,
    verbatimText: Bool? = nil,
    quotedText: String? = nil
  ) {
    self.id = UUID().uuidString
    self.role = role
    self.content = content
    self.created = nil
    self.hasImage = hasImage
    self.kind = kind
    self.imageCount = imageCount
    self.attachmentName = attachmentName
    self.attachmentText = attachmentText
    self.verbatimText = verbatimText
    self.quotedText = quotedText
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? container.decode(String.self, forKey: .id)) ?? UUID().uuidString
    role = try container.decode(String.self, forKey: .role)
    content = try container.decode(String.self, forKey: .content)
    created = try? container.decode(String.self, forKey: .created)
    hasImage = try? container.decode(Bool.self, forKey: .hasImage)
    kind = try? container.decode(String.self, forKey: .kind)
    imageCount = try? container.decode(Int.self, forKey: .imageCount)
    attachmentName = try? container.decode(String.self, forKey: .attachmentName)
    attachmentText = try? container.decode(String.self, forKey: .attachmentText)
    verbatimText = try? container.decode(Bool.self, forKey: .verbatimText)
    quotedText = try? container.decode(String.self, forKey: .quotedText)
  }

  private enum CodingKeys: String, CodingKey {
    case id, role, content, created, hasImage, kind, imageCount
    case attachmentName, attachmentText, verbatimText, quotedText
  }

  var isSummary: Bool { kind == "summary" }
}

/// One conversation, as the PC store holds it. `id` is the store's
/// id once the chat has been saved there; a chat that has never
/// reached the PC carries a "local-" id and is uploaded on the next
/// successful save.
struct ChatConversation: Codable, Identifiable, Equatable {
  var id: String
  var title: String
  var model: String
  var messages: [ChatMessage]
  var created: String?
  var updated: String?

  var isLocalOnly: Bool { id.hasPrefix("local-") }

  init(title: String, model: String, messages: [ChatMessage] = []) {
    self.id = "local-" + UUID().uuidString
    self.title = title
    self.model = model
    self.messages = messages
  }

  /// A chat known by its store id — used to show the chat screen
  /// the moment it is tapped (audit finding 6) while the full body
  /// is still being fetched.
  init(id: String, title: String, model: String, messages: [ChatMessage] = []) {
    self.id = id
    self.title = title
    self.model = model
    self.messages = messages
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    title = (try? container.decode(String.self, forKey: .title)) ?? "Chat"
    model = (try? container.decode(String.self, forKey: .model)) ?? ""
    messages = (try? container.decode([ChatMessage].self, forKey: .messages)) ?? []
    created = try? container.decode(String.self, forKey: .created)
    updated = try? container.decode(String.self, forKey: .updated)
  }

  private enum CodingKeys: String, CodingKey {
    case id, title, model, messages, created, updated
  }
}

/// The list shape (audit finding 14): everything the chat list
/// needs — title, message count, last-active stamp — without
/// downloading a single message body. Served by GET /chats?summary=1.
struct ChatSummary: Codable, Identifiable, Equatable {
  var id: String
  var title: String
  var model: String
  var messageCount: Int
  var created: String?
  var updated: String?

  init(id: String, title: String, model: String, messageCount: Int, created: String? = nil, updated: String? = nil) {
    self.id = id
    self.title = title
    self.model = model
    self.messageCount = messageCount
    self.created = created
    self.updated = updated
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    title = (try? container.decode(String.self, forKey: .title)) ?? "Chat"
    model = (try? container.decode(String.self, forKey: .model)) ?? ""
    messageCount = (try? container.decode(Int.self, forKey: .messageCount)) ?? 0
    created = try? container.decode(String.self, forKey: .created)
    updated = try? container.decode(String.self, forKey: .updated)
  }

  private enum CodingKeys: String, CodingKey {
    case id, title, model, messageCount, created, updated
  }
}

/// A message composed while the PC was unreachable (build 2,
/// offline outbox). The whole chat snapshot rides along so the
/// message survives an app relaunch; `messageID` is the user
/// message waiting for its reply.
struct OutboxItem: Codable {
  var chat: ChatConversation
  var messageID: String
}
