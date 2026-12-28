import Foundation

/// Client for the PC memory store (port 5035) — the house where
/// Doppelganger's chats and memories live. Same service Blind Sight
/// syncs to; this app uses its /chats collection for the
/// conversation log, /context for memory pulled into a new chat,
/// and POST /memories for "Remember this".
///
/// Unlike Blind Sight's silent memory calls, chat reads and writes
/// report failure: the chat list has to be able to say honestly
/// "the PC did not answer" instead of pretending a chat is empty.
enum PCChatService {
  enum ServiceError: Error {
    case badAddress
    case http(Int)
  }

  private static var session: URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 30
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }

  // MARK: - Chats

  static func listChats(base: URL?) async throws -> [ChatConversation] {
    let data = try await data(for: request(base: base, path: "chats", method: "GET"))
    return try JSONDecoder().decode([ChatConversation].self, from: data)
  }

  static func getChat(base: URL?, id: String) async throws -> ChatConversation {
    let data = try await data(for: request(base: base, path: "chats/\(id)", method: "GET"))
    return try JSONDecoder().decode(ChatConversation.self, from: data)
  }

  static func searchChats(base: URL?, query: String) async throws -> [ChatConversation] {
    guard let base else { throw ServiceError.badAddress }
    var components = URLComponents(url: base.appendingPathComponent("chats/search"), resolvingAgainstBaseURL: false)
    components?.queryItems = [URLQueryItem(name: "q", value: query)]
    guard let url = components?.url else { throw ServiceError.badAddress }
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    let data = try await data(for: request)
    return try JSONDecoder().decode([ChatConversation].self, from: data)
  }

  /// Creates the chat on the PC and returns it with its store id.
  static func createChat(base: URL?, chat: ChatConversation) async throws -> ChatConversation {
    var body = chat
    body.id = ""  // the store assigns the real id
    let data = try await data(for: request(base: base, path: "chats", method: "POST", body: body))
    return try JSONDecoder().decode(ChatConversation.self, from: data)
  }

  /// Replaces the stored chat (title, model, messages) and returns
  /// the stored copy with its fresh updated stamp.
  static func updateChat(base: URL?, chat: ChatConversation) async throws -> ChatConversation {
    let data = try await data(for: request(base: base, path: "chats/\(chat.id)", method: "PUT", body: chat))
    return try JSONDecoder().decode(ChatConversation.self, from: data)
  }

  @discardableResult
  static func deleteChat(base: URL?, id: String) async throws -> Bool {
    _ = try await data(for: request(base: base, path: "chats/\(id)", method: "DELETE"))
    return true
  }

  // MARK: - Memory

  /// Memories relevant to a question, to fold into a new chat's
  /// context. Silent-failure like Blind Sight's: a dead memory
  /// service must never block a chat, so this returns empty.
  static func contextMemories(base: URL?, question: String) async -> [String] {
    guard let base,
      var components = URLComponents(url: base.appendingPathComponent("context"), resolvingAgainstBaseURL: false)
    else { return [] }
    components.queryItems = [URLQueryItem(name: "q", value: question)]
    guard let url = components.url else { return [] }
    var request = URLRequest(url: url)
    request.httpMethod = "GET"
    guard let data = try? await session.data(for: request).0,
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
      let memories = json["memories"] as? [String]
    else { return [] }
    return memories
  }

  /// Files one memory. Reports success — the "Remember this"
  /// button tells him plainly whether the note was kept.
  static func saveMemory(base: URL?, text: String) async -> Bool {
    guard let base else { return false }
    var request = URLRequest(url: base.appendingPathComponent("memories"))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try? JSONSerialization.data(withJSONObject: ["text": text])
    do {
      let (_, response) = try await session.data(for: request)
      guard let http = response as? HTTPURLResponse else { return false }
      return (200..<300).contains(http.statusCode)
    } catch {
      return false
    }
  }

  // MARK: - Plumbing

  private static func request(base: URL?, path: String, method: String, body: ChatConversation? = nil) throws -> URLRequest {
    guard let base else { throw ServiceError.badAddress }
    var request = URLRequest(url: base.appendingPathComponent(path))
    request.httpMethod = method
    if let body {
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = try JSONEncoder().encode(body)
    }
    return request
  }

  private static func data(for request: URLRequest) async throws -> Data {
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse else { throw ServiceError.http(-1) }
    guard (200..<300).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
    return data
  }
}
