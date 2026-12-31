import Foundation

/// Streaming chat against the PC's Ollama native API
/// (POST /api/chat, one JSON object per line). Tokens are handed
/// back through a callback as they arrive; cancelling the awaiting
/// task cancels the request, which is how the Stop button works.
///
/// Build 2: one shared session for every call (audit finding 12 —
/// build 1 built a fresh ephemeral session per call and never
/// invalidated it), and every entry point takes the candidate base
/// URLs in order, so the home-network address is tried when the
/// Tailscale address does not answer (feature 15). A fallback is
/// only attempted on a transport failure before any reply text has
/// streamed — never mid-reply.
enum OllamaClient {
  enum ClientError: Error {
    case badAddress
    case http(Int)
    case server(String)
  }

  struct OutgoingMessage {
    let role: String
    let content: String
    let images: [String]

    init(role: String, content: String, images: [String] = []) {
      self.role = role
      self.content = content
      self.images = images
    }
  }

  private struct ChatRequestBody: Encodable {
    struct Message: Encodable {
      let role: String
      let content: String
      let images: [String]?
    }
    struct Options: Encodable {
      let num_ctx: Int
    }
    let model: String
    let messages: [Message]
    let stream: Bool
    let keep_alive: String
    let options: Options
  }

  private struct StreamLine: Decodable {
    struct Message: Decodable {
      let content: String?
    }
    let message: Message?
    let done: Bool?
    let error: String?
  }

  private struct TagsResponse: Decodable {
    struct Model: Decodable { let name: String }
    let models: [Model]
  }

  private struct RunningResponse: Decodable {
    struct Model: Decodable { let name: String }
    let models: [Model]
  }

  private struct GenerateBody: Encodable {
    let model: String
    let prompt: String
    let stream: Bool
    let keep_alive: String
  }

  /// The one session, reused for all calls. It tolerates a cold
  /// model: the first token of the day can take a while to arrive
  /// while the model loads, so the request fuse is long (build 2
  /// feature 2 — build 1's effective patience died at ~36 s when
  /// the URLSession default gave up and the hang-up aborted the
  /// model load on the PC).
  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 600
    configuration.timeoutIntervalForResource = 1200
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }()

  // MARK: - Model housekeeping

  /// The models installed on the PC (GET /api/tags), for the
  /// server-driven picker (build 2 feature 1).
  static func listModels(bases: [URL]) async throws -> [String] {
    let data = try await get(bases: bases, path: "api/tags")
    return try JSONDecoder().decode(TagsResponse.self, from: data).models.map(\.name)
  }

  /// The models loaded and awake right now (GET /api/ps), for the
  /// awake-status line (build 2 feature 3).
  static func loadedModels(bases: [URL]) async throws -> [String] {
    let data = try await get(bases: bases, path: "api/ps")
    return try JSONDecoder().decode(RunningResponse.self, from: data).models.map(\.name)
  }

  /// Loads a model and asks Ollama to keep it warm — the Wake
  /// button (feature 5) and pre-warm on open (feature 11). Returns
  /// once the model is resident.
  static func warmUp(bases: [URL], model: String) async throws {
    guard !bases.isEmpty else { throw ClientError.badAddress }
    let body = try JSONEncoder().encode(
      GenerateBody(model: model, prompt: "", stream: false, keep_alive: "30m"))
    var lastError: Error?
    for base in bases {
      var request = URLRequest(url: base.appendingPathComponent("api/generate"))
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = body
      do {
        let (_, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.http(-1) }
        guard (200..<300).contains(http.statusCode) else { throw ClientError.http(http.statusCode) }
        return
      } catch let error as URLError {
        lastError = error
        continue
      }
    }
    throw lastError ?? ClientError.badAddress
  }

  // MARK: - Chat

  /// Streams one reply. `onToken` fires per chunk with the new
  /// text; the function returns the full reply when the model is
  /// done. Throws on transport or HTTP failure; CancellationError
  /// when the caller cancels (the Stop button).
  static func streamChat(
    bases: [URL],
    model: String,
    messages: [OutgoingMessage],
    numCtx: Int,
    onToken: @escaping (String) -> Void
  ) async throws -> String {
    guard !bases.isEmpty else { throw ClientError.badAddress }
    let body = try JSONEncoder().encode(
      ChatRequestBody(
        model: model,
        messages: messages.map {
          ChatRequestBody.Message(
            role: $0.role,
            content: $0.content,
            images: $0.images.isEmpty ? nil : $0.images
          )
        },
        stream: true,
        keep_alive: "30m",
        options: .init(num_ctx: numCtx)
      ))
    var lastError: Error?
    for base in bases {
      var streamedAny = false
      do {
        return try await streamOnce(base: base, body: body) { piece in
          streamedAny = true
          onToken(piece)
        }
      } catch let error as URLError {
        if streamedAny { throw error }
        lastError = error
        continue
      }
    }
    throw lastError ?? ClientError.badAddress
  }

  private static func streamOnce(
    base: URL,
    body: Data,
    onToken: @escaping (String) -> Void
  ) async throws -> String {
    var request = URLRequest(url: base.appendingPathComponent("api/chat"))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = body

    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse else { throw ClientError.http(-1) }
    guard (200..<300).contains(http.statusCode) else { throw ClientError.http(http.statusCode) }

    var full = ""
    var sawDone = false
    for try await line in bytes.lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
      guard let chunk = try? JSONDecoder().decode(StreamLine.self, from: data) else { continue }
      if let error = chunk.error { throw ClientError.server(error) }
      if let piece = chunk.message?.content, !piece.isEmpty {
        full += piece
        onToken(piece)
      }
      if chunk.done == true {
        sawDone = true
        break
      }
    }
    // A stream that simply closes without its done line is a
    // failure, not a finished reply (build 4, audit bug 3): the
    // partial text takes the marked "stopped early" path instead
    // of landing in the chat as if it were whole.
    guard sawDone else { throw ClientError.server("The reply ended before it finished.") }
    return full
  }

  /// One non-streaming completion, for the housekeeping calls
  /// (rolling summary, auto-title). Returns the reply text.
  static func complete(
    bases: [URL],
    model: String,
    messages: [OutgoingMessage],
    numCtx: Int
  ) async throws -> String {
    guard !bases.isEmpty else { throw ClientError.badAddress }
    let body = try JSONEncoder().encode(
      ChatRequestBody(
        model: model,
        messages: messages.map {
          ChatRequestBody.Message(
            role: $0.role,
            content: $0.content,
            images: $0.images.isEmpty ? nil : $0.images
          )
        },
        stream: false,
        keep_alive: "30m",
        options: .init(num_ctx: numCtx)
      ))
    var lastError: Error?
    for base in bases {
      var request = URLRequest(url: base.appendingPathComponent("api/chat"))
      request.httpMethod = "POST"
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
      request.httpBody = body
      do {
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ClientError.http(-1) }
        guard (200..<300).contains(http.statusCode) else { throw ClientError.http(http.statusCode) }
        let decoded = try JSONDecoder().decode(StreamLine.self, from: data)
        if let error = decoded.error { throw ClientError.server(error) }
        return decoded.message?.content ?? ""
      } catch let error as URLError {
        lastError = error
        continue
      }
    }
    throw lastError ?? ClientError.badAddress
  }

  // MARK: - Plumbing

  private static func get(bases: [URL], path: String) async throws -> Data {
    guard !bases.isEmpty else { throw ClientError.badAddress }
    var lastError: Error?
    for base in bases {
      do {
        let (data, response) = try await session.data(
          for: URLRequest(url: base.appendingPathComponent(path)))
        guard let http = response as? HTTPURLResponse else { throw ClientError.http(-1) }
        guard (200..<300).contains(http.statusCode) else { throw ClientError.http(http.statusCode) }
        return data
      } catch let error as URLError {
        lastError = error
        continue
      }
    }
    throw lastError ?? ClientError.badAddress
  }
}

/// Thread-safe text buffer between Ollama's token callback (which
/// arrives off the main actor) and the store's published chat
/// (audit finding 13): pieces accumulate here and the store drains
/// them at a capped rate instead of republishing the whole
/// conversation for every chunk.
final class StreamBuffer: @unchecked Sendable {
  private let lock = NSLock()
  private var pending = ""

  func append(_ piece: String) {
    lock.lock()
    pending += piece
    lock.unlock()
  }

  func drain() -> String {
    lock.lock()
    let text = pending
    pending = ""
    lock.unlock()
    return text
  }
}
