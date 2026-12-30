import Foundation

/// Chat against OpenRouter's OpenAI-compatible API (build 3):
/// POST /v1/chat/completions with the key as a Bearer header,
/// streamed back as server-sent events ("data:" lines). The
/// surface mirrors OllamaClient's — same outgoing messages, same
/// token callback, same cancellation story — so ChatStore's
/// generation lifecycle (buffer, announcements, stop, regenerate)
/// is shared by both backends.
///
/// Photos ride as OpenAI-style image content parts: a data URI
/// carrying the same base64 JPEG the Ollama path sends. A message
/// with no photo stays a plain text content string.
enum OpenRouterClient {
  enum ClientError: Error {
    case badAddress
    case noKey
    case http(Int, String?)
    case server(String)
  }

  private struct ChatRequestBody: Encodable {
    struct Message: Encodable {
      struct Part: Encodable {
        struct ImageURL: Encodable {
          let url: String
        }
        let type: String
        let text: String?
        let image_url: ImageURL?

        static func text(_ value: String) -> Part {
          Part(type: "text", text: value, image_url: nil)
        }

        static func image(base64: String) -> Part {
          Part(
            type: "image_url", text: nil,
            image_url: ImageURL(url: "data:image/jpeg;base64,\(base64)"))
        }
      }

      let role: String
      // Exactly one of the two shapes is encoded: a plain string
      // for text-only messages, a parts array when a photo rides.
      let textContent: String?
      let parts: [Part]?

      func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(role, forKey: .role)
        if let parts {
          try container.encode(parts, forKey: .content)
        } else {
          try container.encode(textContent ?? "", forKey: .content)
        }
      }

      private enum CodingKeys: String, CodingKey {
        case role, content
      }

      static func from(_ message: OllamaClient.OutgoingMessage) -> Message {
        if message.images.isEmpty {
          return Message(role: message.role, textContent: message.content, parts: nil)
        }
        var parts: [Part] = []
        if !message.content.isEmpty { parts.append(.text(message.content)) }
        for image in message.images { parts.append(.image(base64: image)) }
        return Message(role: message.role, textContent: nil, parts: parts)
      }
    }

    let model: String
    let messages: [Message]
    let stream: Bool
  }

  private struct StreamChunk: Decodable {
    struct Choice: Decodable {
      struct Delta: Decodable {
        let content: String?
      }
      let delta: Delta?
    }
    struct ErrorBody: Decodable {
      let message: String?
    }
    let choices: [Choice]?
    let error: ErrorBody?
  }

  private struct CompletionResponse: Decodable {
    struct Choice: Decodable {
      struct Message: Decodable {
        let content: String?
      }
      let message: Message?
    }
    struct ErrorBody: Decodable {
      let message: String?
    }
    let choices: [Choice]?
    let error: ErrorBody?
  }

  private struct ErrorResponse: Decodable {
    struct ErrorBody: Decodable {
      let message: String?
    }
    let error: ErrorBody?
  }

  private struct ModelsResponse: Decodable {
    struct Model: Decodable { let id: String }
    let data: [Model]
  }

  /// One shared session, with the same long fuses as the Ollama
  /// path: a first reply can take a while, and a hang-up helps no
  /// one.
  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.default
    configuration.timeoutIntervalForRequest = 600
    configuration.timeoutIntervalForResource = 1200
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }()

  // MARK: - Model list

  /// The models OpenRouter offers (GET /v1/models), for the
  /// picker. Sorted so the list is stable between fetches.
  static func listModels(endpoint: URL, apiKey: String) async throws -> [String] {
    var request = URLRequest(url: endpoint.appendingPathComponent("models"))
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    let (data, response) = try await session.data(for: request)
    try check(response, data: data)
    return try JSONDecoder().decode(ModelsResponse.self, from: data).data.map(\.id).sorted()
  }

  // MARK: - Chat

  /// Streams one reply, exactly like the Ollama path: `onToken`
  /// fires per chunk, the full reply is returned at the end, and
  /// cancelling the awaiting task cancels the request (Stop).
  static func streamChat(
    endpoint: URL,
    apiKey: String,
    model: String,
    messages: [OllamaClient.OutgoingMessage],
    onToken: @escaping (String) -> Void
  ) async throws -> String {
    let body = try JSONEncoder().encode(
      ChatRequestBody(
        model: model,
        messages: messages.map(ChatRequestBody.Message.from),
        stream: true
      ))
    var request = URLRequest(url: endpoint.appendingPathComponent("chat/completions"))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    request.httpBody = body

    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse else { throw ClientError.http(-1, nil) }
    guard (200..<300).contains(http.statusCode) else {
      // A failed stream's body is the error document; read what
      // arrived so the failure can be named, then throw.
      var collected = Data()
      for try await byte in bytes { collected.append(byte) }
      throw ClientError.http(http.statusCode, serverMessage(in: collected))
    }

    var full = ""
    for try await line in bytes.lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard trimmed.hasPrefix("data:") else { continue }
      let payload = String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespaces)
      if payload == "[DONE]" { break }
      guard let data = payload.data(using: .utf8),
        let chunk = try? JSONDecoder().decode(StreamChunk.self, from: data)
      else { continue }
      if let message = chunk.error?.message { throw ClientError.server(message) }
      if let piece = chunk.choices?.first?.delta?.content, !piece.isEmpty {
        full += piece
        onToken(piece)
      }
    }
    return full
  }

  /// One non-streaming completion, for the housekeeping calls
  /// (rolling summary, auto-title) — the OpenRouter twin of
  /// OllamaClient.complete.
  static func complete(
    endpoint: URL,
    apiKey: String,
    model: String,
    messages: [OllamaClient.OutgoingMessage]
  ) async throws -> String {
    let body = try JSONEncoder().encode(
      ChatRequestBody(
        model: model,
        messages: messages.map(ChatRequestBody.Message.from),
        stream: false
      ))
    var request = URLRequest(url: endpoint.appendingPathComponent("chat/completions"))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    request.httpBody = body

    let (data, response) = try await session.data(for: request)
    try check(response, data: data)
    let decoded = try JSONDecoder().decode(CompletionResponse.self, from: data)
    if let message = decoded.error?.message { throw ClientError.server(message) }
    return decoded.choices?.first?.message?.content ?? ""
  }

  // MARK: - Plumbing

  private static func check(_ response: URLResponse, data: Data) throws {
    guard let http = response as? HTTPURLResponse else { throw ClientError.http(-1, nil) }
    guard (200..<300).contains(http.statusCode) else {
      throw ClientError.http(http.statusCode, serverMessage(in: data))
    }
  }

  private static func serverMessage(in data: Data) -> String? {
    let decoded = try? JSONDecoder().decode(ErrorResponse.self, from: data)
    let message = decoded?.error?.message?.trimmingCharacters(in: .whitespacesAndNewlines)
    return (message?.isEmpty == false) ? message : nil
  }
}
