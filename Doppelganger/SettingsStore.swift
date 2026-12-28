import Foundation

/// Doppelganger's settings, in plain UserDefaults. No accounts, no
/// keys: the only address is the PC's, pre-filled with Kita's
/// Tailscale address, and the only real choice is which of the two
/// PC models answers.
@MainActor
final class SettingsStore: ObservableObject {
  static let mainModel = "qwen3-vl:8b-instruct"
  static let rollbackModel = "qwen2.5vl:7b"
  static let modelChoices = [mainModel, rollbackModel]

  private let defaults = UserDefaults.standard

  /// The PC's Ollama address. The memory store's address is derived
  /// from it (same host, port 5035), the way Blind Sight derives it.
  @Published var pcAddress: String {
    didSet { defaults.set(pcAddress, forKey: Keys.pcAddress) }
  }

  @Published var model: String {
    didSet { defaults.set(model, forKey: Keys.model) }
  }

  /// Read each reply aloud as it finishes. Default OFF (Kita's
  /// pick): speech never starts on its own unless he turns this on.
  @Published var autoReadAloud: Bool {
    didSet { defaults.set(autoReadAloud, forKey: Keys.autoReadAloud) }
  }

  /// His standing instructions, in his own words, sent as the
  /// system prompt at the head of every chat.
  @Published var standingInstructions: String {
    didSet { defaults.set(standingInstructions, forKey: Keys.standingInstructions) }
  }

  init() {
    pcAddress = defaults.string(forKey: Keys.pcAddress) ?? "http://100.75.74.122:11434"
    model = defaults.string(forKey: Keys.model) ?? SettingsStore.mainModel
    autoReadAloud = defaults.bool(forKey: Keys.autoReadAloud)
    standingInstructions = defaults.string(forKey: Keys.standingInstructions) ?? ""
  }

  /// Ollama base URL, normalized: scheme added when missing, no
  /// trailing slash.
  var ollamaBaseURL: URL? {
    var text = pcAddress.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if !text.contains("://") { text = "http://" + text }
    while text.hasSuffix("/") { text.removeLast() }
    return URL(string: text)
  }

  /// Memory store base URL: same host as Ollama, port 5035.
  var memoryBaseURL: URL? {
    guard let ollama = ollamaBaseURL,
      var components = URLComponents(url: ollama, resolvingAgainstBaseURL: false),
      let host = components.host, !host.isEmpty
    else { return nil }
    components.port = 5035
    components.path = ""
    components.query = nil
    components.fragment = nil
    return components.url
  }

  private enum Keys {
    static let pcAddress = "settings.pcAddress"
    static let model = "settings.model"
    static let autoReadAloud = "settings.autoReadAloud"
    static let standingInstructions = "settings.standingInstructions"
  }
}
