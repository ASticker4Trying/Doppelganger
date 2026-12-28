import Foundation

/// Streaming chat against the PC's Ollama native API
/// (POST /api/chat, one JSON object per line). Tokens are handed
/// back through a callback as they arrive; cancelling the awaiting
/// task cancels the request, which is how the Stop button works.
enum OllamaClient {
  enum ClientError: Error {
    case badAddress
    case http(Int)
    case server(String)
  }

  struct OutgoingMessage {
    let role: String
    let content: String
    let imageBase64: String?
  }

  private struct ChatRequestBody: Encodable {
    struct Message: Encodable {
      let role: String
      let content: String
      let images: [String]?
    }
    let model: String
    let messages: [Message]
    let stream: Bool
  }

  private struct StreamLine: Decodable {
    struct Message: Decodable {
      let content: String?
    }
    let message: Message?
    let done: Bool?
    let error: String?
  }

  /// A session that tolerates a cold model: the first token of the
  /// day can take half a minute while the model loads.
  private static var session: URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 600
    configuration.timeoutIntervalForResource = 1200
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }

  /// Streams one reply. `onToken` fires per chunk with the new
  /// text; the function returns the full reply when the model is
  /// done. Throws on transport or HTTP failure; CancellationError
  /// when the caller cancels (the Stop button).
  static func streamChat(
    base: URL?,
    model: String,
    messages: [OutgoingMessage],
    onToken: @escaping (String) -> Void
  ) async throws -> String {
    guard let base else { throw ClientError.badAddress }
    var request = URLRequest(url: base.appendingPathComponent("api/chat"))
    request.httpMethod = "POST"
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    let body = ChatRequestBody(
      model: model,
      messages: messages.map {
        ChatRequestBody.Message(
          role: $0.role,
          content: $0.content,
          images: $0.imageBase64.map { [$0] }
        )
      },
      stream: true
    )
    request.httpBody = try JSONEncoder().encode(body)

    let (bytes, response) = try await session.bytes(for: request)
    guard let http = response as? HTTPURLResponse else { throw ClientError.http(-1) }
    guard (200..<300).contains(http.statusCode) else { throw ClientError.http(http.statusCode) }

    var full = ""
    for try await line in bytes.lines {
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
      guard let chunk = try? JSONDecoder().decode(StreamLine.self, from: data) else { continue }
      if let error = chunk.error { throw ClientError.server(error) }
      if let piece = chunk.message?.content, !piece.isEmpty {
        full += piece
        onToken(piece)
      }
      if chunk.done == true { break }
    }
    return full
  }
}
