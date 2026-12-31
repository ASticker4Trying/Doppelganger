import Foundation

/// Client for the PC memory store (port 5035) — the house where
/// Doppelganger's chats and memories live. Same service Blind Sight
/// syncs to; this app uses its /chats collection for the
/// conversation log, /context for memory pulled into a new chat,
/// POST /memories for "Remember this", and POST /notes for the
/// reply toolkit's "Save as a note".
///
/// Build 2: one shared session per timeout class (audit finding
/// 12), candidate base URLs tried in order on transport failure
/// (feature 15, LAN fallback), a summaries list call that carries
/// no message bodies (audit finding 14), and a context fetch on a
/// short fuse so a hung memory service can never gate a reply
/// (audit finding 11).
enum PCChatService {
  enum ServiceError: Error {
    case badAddress
    case http(Int)
  }

  /// The one session for chat traffic, reused for every call.
  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 15
    configuration.timeoutIntervalForResource = 30
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }()

  /// A short-fuse session for the memory-context fetch only:
  /// memories improve a prompt, they never gate one.
  private static let contextSession: URLSession = {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 2.5
    configuration.timeoutIntervalForResource = 5
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }()

  // MARK: - Chats

  /// The chat list, summaries only: id, title, model, message
  /// count, stamps. No message bodies cross the wire.
  static func listSummaries(bases: [URL]) async throws -> [ChatSummary] {
    let data = try await data(bases: bases, makeRequest: { base in
      var components = URLComponents(
        url: base.appendingPathComponent("chats"), resolvingAgainstBaseURL: false)
      components?.queryItems = [URLQueryItem(name: "summary", value: "1")]
      guard let url = components?.url else { throw ServiceError.badAddress }
      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      return request
    })
    return try JSONDecoder().decode([ChatSummary].self, from: data)
  }

  static func getChat(bases: [URL], id: String) async throws -> ChatConversation {
    let data = try await data(bases: bases, makeRequest: { base in
      var request = URLRequest(url: base.appendingPathComponent("chats/\(id)"))
      request.httpMethod = "GET"
      return request
    })
    return try JSONDecoder().decode(ChatConversation.self, from: data)
  }

  static func searchChats(bases: [URL], query: String) async throws -> [ChatConversation] {
    let data = try await data(bases: bases, makeRequest: { base in
      var components = URLComponents(
        url: base.appendingPathComponent("chats/search"), resolvingAgainstBaseURL: false)
      components?.queryItems = [URLQueryItem(name: "q", value: query)]
      guard let url = components?.url else { throw ServiceError.badAddress }
      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      return request
    })
    return try JSONDecoder().decode([ChatConversation].self, from: data)
  }

  /// Creates the chat on the PC and returns it with its store id.
  static func createChat(bases: [URL], chat: ChatConversation) async throws -> ChatConversation {
    var body = chat
    body.id = ""  // the store assigns the real id
    let data = try await data(bases: bases, makeRequest: { base in
      try request(base: base, path: "chats", method: "POST", body: body)
    })
    return try JSONDecoder().decode(ChatConversation.self, from: data)
  }

  /// Replaces the stored chat (title, model, messages) and returns
  /// the stored copy with its fresh updated stamp.
  static func updateChat(bases: [URL], chat: ChatConversation) async throws -> ChatConversation {
    let data = try await data(bases: bases, makeRequest: { base in
      try request(base: base, path: "chats/\(chat.id)", method: "PUT", body: chat)
    })
    return try JSONDecoder().decode(ChatConversation.self, from: data)
  }

  @discardableResult
  static func deleteChat(bases: [URL], id: String) async throws -> Bool {
    _ = try await data(bases: bases, makeRequest: { base in
      var request = URLRequest(url: base.appendingPathComponent("chats/\(id)"))
      request.httpMethod = "DELETE"
      return request
    })
    return true
  }

  // MARK: - Memory

  /// Memories relevant to a question, to fold into a chat's
  /// context. Silent-failure like Blind Sight's, and on a short
  /// fuse (audit finding 11): a dead memory service must never
  /// block or delay a chat, so this returns empty, quickly.
  ///
  /// Build 4 (audit M1/M2): the fetch walks every candidate base
  /// like the rest of the service — build 3 tried only the first
  /// address, so a dead Tailscale path left chats memory-free
  /// while everything else worked over the LAN fallback. The
  /// result also reports whether any base actually answered:
  /// the caller latches "fetched" only on a fetch that reached
  /// the store, so one hiccup cannot silence memory for a whole
  /// chat session.
  static func contextMemories(bases: [URL], question: String) async -> (memories: [String], reached: Bool) {
    for base in bases {
      guard var components = URLComponents(
        url: base.appendingPathComponent("context"), resolvingAgainstBaseURL: false)
      else { continue }
      components.queryItems = [URLQueryItem(name: "q", value: question)]
      guard let url = components.url else { continue }
      var request = URLRequest(url: url)
      request.httpMethod = "GET"
      guard let (data, response) = try? await contextSession.data(for: request),
        let http = response as? HTTPURLResponse
      else { continue }
      // An HTTP answer, good or bad, is an answer — but only a
      // success means the store was reached.
      guard (200..<300).contains(http.statusCode) else { continue }
      let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
      let memories = json?["memories"] as? [String]
      return (memories ?? [], true)
    }
    return ([], false)
  }

  /// Files one memory. Reports success — the "Remember this"
  /// button tells him plainly whether the note was kept.
  static func saveMemory(bases: [URL], text: String) async -> Bool {
    await postJSON(bases: bases, path: "memories", object: ["text": text])
  }

  /// Files one note (the reply toolkit's "Save as a note"). The
  /// store's /notes collection is Blind Sight's structured mirror;
  /// a saved reply rides along as kind "reply".
  static func saveNote(bases: [URL], text: String) async -> Bool {
    await postJSON(bases: bases, path: "notes", object: ["text": text, "kind": "reply"])
  }

  // MARK: - Plumbing

  private static func postJSON(bases: [URL], path: String, object: [String: String]) async -> Bool {
    guard !bases.isEmpty,
      let body = try? JSONSerialization.data(withJSONObject: object)
    else { return false }
    for base in bases {
      var request = URLRequest(url: base.appendingPathComponent(path))
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = body
      do {
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { continue }
        return (200..<300).contains(http.statusCode)
      } catch {
        continue
      }
    }
    return false
  }

  private static func request(base: URL, path: String, method: String, body: ChatConversation) throws -> URLRequest {
    var request = URLRequest(url: base.appendingPathComponent(path))
    request.httpMethod = method
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(body)
    return request
  }

  /// Runs a request against each candidate base in order; only a
  /// transport failure (URLError) moves on to the next base — an
  /// HTTP answer, good or bad, is an answer.
  private static func data(bases: [URL], makeRequest: (URL) throws -> URLRequest) async throws -> Data {
    guard !bases.isEmpty else { throw ServiceError.badAddress }
    var lastError: Error?
    for base in bases {
      do {
        let request = try makeRequest(base)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ServiceError.http(-1) }
        guard (200..<300).contains(http.statusCode) else { throw ServiceError.http(http.statusCode) }
        return data
      } catch let error as URLError {
        lastError = error
        continue
      }
    }
    throw lastError ?? ServiceError.badAddress
  }
}
