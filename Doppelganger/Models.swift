import Foundation

/// One message in a stored chat. The shape matches the PC memory
/// store's /chats collection: role and content are the record; the
/// store keeps any extra fields verbatim, so the app also keeps a
/// local id and a note of whether a photo rode along (the photo
/// itself is sent to the model, never stored — megabytes of base64
/// do not belong in the chat log).
struct ChatMessage: Codable, Identifiable, Equatable {
  var id: String
  let role: String  // "user" or "assistant"
  var content: String
  var created: String?
  var hasImage: Bool?

  init(role: String, content: String, hasImage: Bool? = nil) {
    self.id = UUID().uuidString
    self.role = role
    self.content = content
    self.created = nil
    self.hasImage = hasImage
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = (try? container.decode(String.self, forKey: .id)) ?? UUID().uuidString
    role = try container.decode(String.self, forKey: .role)
    content = try container.decode(String.self, forKey: .content)
    created = try? container.decode(String.self, forKey: .created)
    hasImage = try? container.decode(Bool.self, forKey: .hasImage)
  }

  private enum CodingKeys: String, CodingKey {
    case id, role, content, created, hasImage
  }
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
