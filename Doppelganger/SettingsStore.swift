import Foundation

/// Who answers chats (build 3): the model on his PC over Ollama,
/// as builds 1–2 worked, or OpenRouter's cloud models. Chats and
/// memory live on the PC in BOTH modes — the mode only picks who
/// writes the replies.
enum ChatProviderMode: String, CaseIterable {
  case pc
  case openRouter

  var label: String {
    switch self {
    case .pc: return "Your PC"
    case .openRouter: return "OpenRouter"
    }
  }
}

/// Doppelganger's settings, in plain UserDefaults — except the
/// one secret: the OpenRouter API key lives in the Keychain
/// (build 3, the same standard Blind Sight uses) and is never
/// written here. The PC addresses are pre-filled with Kita's
/// Tailscale address, and the PC model choice comes from the PC
/// itself (build 2: the picker lists whatever /api/tags reports —
/// no model names are baked into the app).
@MainActor
final class SettingsStore: ObservableObject {
  /// The everyday model as of build 2 (Kita's order, Dec 28, 2026:
  /// everything runs the 4B; the 8B stays on the PC, dormant).
  static let defaultModel = "qwen3-vl:4b-instruct"
  /// Build 1's default. A phone still carrying it as the stored
  /// choice is migrated to the 4B on first launch of build 2.
  static let legacyMainModel = "qwen3-vl:8b-instruct"
  static let rollbackModel = "qwen2.5vl:7b"

  /// Build 3's OpenRouter default (Kita's pick, Dec 29, 2026 —
  /// the exact string matters; Haiku 4.5 is a different, pricier
  /// model).
  static let defaultOpenRouterModel = "anthropic/claude-haiku-5.5"
  static let defaultOpenRouterEndpoint = "https://openrouter.ai/api/v1"

  static let contextChoices = [2048, 4096, 8192, 16384]

  private let defaults = UserDefaults.standard

  /// The PC's Ollama address (Tailscale). The memory store's
  /// address is derived from it (same host, port 5035).
  @Published var pcAddress: String {
    didSet { defaults.set(pcAddress, forKey: Keys.pcAddress) }
  }

  /// The PC's home-network address (build 2, LAN fallback): tried
  /// second whenever the main address does not answer.
  @Published var lanAddress: String {
    didSet { defaults.set(lanAddress, forKey: Keys.lanAddress) }
  }

  @Published var model: String {
    didSet { defaults.set(model, forKey: Keys.model) }
  }

  /// The models the PC reported on the last successful /api/tags
  /// fetch; empty until the first fetch lands.
  @Published var availableModels: [String] = []

  /// Who answers (build 3). PC is the default and the original
  /// behavior; OpenRouter is opt-in, chosen in Settings.
  @Published var providerMode: ChatProviderMode {
    didSet { defaults.set(providerMode.rawValue, forKey: Keys.providerMode) }
  }

  /// The OpenRouter model, chosen from OpenRouter's own list.
  @Published var openRouterModel: String {
    didSet { defaults.set(openRouterModel, forKey: Keys.openRouterModel) }
  }

  /// The OpenRouter endpoint. Pre-filled; editable in case it
  /// ever moves.
  @Published var openRouterEndpoint: String {
    didSet { defaults.set(openRouterEndpoint, forKey: Keys.openRouterEndpoint) }
  }

  /// The models OpenRouter reported on the last successful
  /// /v1/models fetch; empty until the first fetch lands.
  @Published var availableOpenRouterModels: [String] = []

  /// Whether an OpenRouter key is saved in the Keychain. The key
  /// itself is never held in a published property — it is read
  /// from the Keychain at the moment a request is made.
  @Published var openRouterKeyPresent: Bool = false

  /// Read each reply aloud as it finishes. Default OFF (Kita's
  /// pick): speech never starts on its own unless he turns this on.
  @Published var autoReadAloud: Bool {
    didSet { defaults.set(autoReadAloud, forKey: Keys.autoReadAloud) }
  }

  /// Doppelganger's own read-aloud speed, in percent (audit
  /// finding 5: build 1 read a key in Blind Sight's sandbox, which
  /// it could never see). 50 percent is normal speed on the
  /// AVSpeech scale; the mapping lives in SpeechController.
  @Published var speechRatePercent: Int {
    didSet { defaults.set(speechRatePercent, forKey: Keys.speechRatePercent) }
  }

  /// Shape replies for the braille display (build 2 #13): short
  /// plain sentences, no markdown, lists, or tables — asked of the
  /// model in the system prompt, on top of the render-layer
  /// cleaning that always applies.
  @Published var brailleCleanFormatting: Bool {
    didSet { defaults.set(brailleCleanFormatting, forKey: Keys.brailleCleanFormatting) }
  }

  /// The model's context window, in tokens (build 2 #16).
  @Published var numCtx: Int {
    didSet { defaults.set(numCtx, forKey: Keys.numCtx) }
  }

  /// His standing instructions, in his own words, sent as the
  /// system prompt at the head of every chat.
  @Published var standingInstructions: String {
    didSet { defaults.set(standingInstructions, forKey: Keys.standingInstructions) }
  }

  /// Rolling chat summaries on the PC (build 4, chat commits):
  /// each chat's record on the PC carries a summary of the
  /// conversation so far alongside its full transcript, and
  /// reopening a chat brings the summary back into context.
  /// Default ON. Chats themselves are always saved on the PC —
  /// this governs only the summary.
  @Published var chatSummarySync: Bool {
    didSet { defaults.set(chatSummarySync, forKey: Keys.chatSummarySync) }
  }

  init() {
    pcAddress = defaults.string(forKey: Keys.pcAddress) ?? "http://100.75.74.122:11434"
    lanAddress = defaults.string(forKey: Keys.lanAddress) ?? "http://192.168.12.177:11434"
    let storedModel = defaults.string(forKey: Keys.model)
    if storedModel == nil || storedModel == SettingsStore.legacyMainModel {
      // Local constant first: `model` itself cannot be read back
      // until every stored property is initialized.
      let resolved = SettingsStore.defaultModel
      model = resolved
      defaults.set(resolved, forKey: Keys.model)
    } else {
      model = storedModel!
    }
    providerMode = ChatProviderMode(rawValue: defaults.string(forKey: Keys.providerMode) ?? "") ?? .pc
    openRouterModel = defaults.string(forKey: Keys.openRouterModel) ?? SettingsStore.defaultOpenRouterModel
    openRouterEndpoint = defaults.string(forKey: Keys.openRouterEndpoint) ?? SettingsStore.defaultOpenRouterEndpoint
    openRouterKeyPresent = KeychainStore.has(KeychainAccount.openRouterAPIKey)
    autoReadAloud = defaults.bool(forKey: Keys.autoReadAloud)
    let storedRate = defaults.integer(forKey: Keys.speechRatePercent)
    speechRatePercent = storedRate == 0 ? 65 : min(max(storedRate, 10), 100)
    brailleCleanFormatting = defaults.bool(forKey: Keys.brailleCleanFormatting)
    let storedCtx = defaults.integer(forKey: Keys.numCtx)
    numCtx = SettingsStore.contextChoices.contains(storedCtx) ? storedCtx : 4096
    standingInstructions = defaults.string(forKey: Keys.standingInstructions) ?? ""
    chatSummarySync = defaults.object(forKey: Keys.chatSummarySync) as? Bool ?? true
  }

  // MARK: - Addresses

  /// Candidate Ollama base URLs, main address first, home-network
  /// address second (build 2 #15). Duplicates are dropped.
  var ollamaBaseURLs: [URL] {
    var urls: [URL] = []
    for raw in [pcAddress, lanAddress] {
      if let url = Self.normalizedBase(raw), !urls.contains(url) {
        urls.append(url)
      }
    }
    return urls
  }

  /// Candidate memory-store base URLs, in the same order.
  var memoryBaseURLs: [URL] {
    ollamaBaseURLs.compactMap { Self.memoryBase(from: $0) }
  }

  var ollamaBaseURL: URL? { ollamaBaseURLs.first }
  var memoryBaseURL: URL? { memoryBaseURLs.first }

  // MARK: - OpenRouter (build 3)

  /// The model that answers in the current mode: the PC pick in
  /// PC mode, the OpenRouter pick in OpenRouter mode. Chats are
  /// stamped with it, so the record says who wrote the replies.
  var activeModel: String {
    providerMode == .openRouter ? openRouterModel : model
  }

  var openRouterBaseURL: URL? {
    Self.normalizedBase(openRouterEndpoint)
  }

  /// The saved OpenRouter key, read from the Keychain at the
  /// moment of use. Nil when no key is saved.
  var openRouterAPIKey: String? {
    KeychainStore.get(KeychainAccount.openRouterAPIKey)
  }

  /// Saves (or, given an empty value, removes) the OpenRouter key
  /// in the Keychain and refreshes the presence flag the Settings
  /// screen reads.
  func setOpenRouterAPIKey(_ value: String) {
    KeychainStore.set(
      value.trimmingCharacters(in: .whitespacesAndNewlines),
      account: KeychainAccount.openRouterAPIKey)
    refreshOpenRouterKeyPresent()
  }

  func refreshOpenRouterKeyPresent() {
    openRouterKeyPresent = KeychainStore.has(KeychainAccount.openRouterAPIKey)
  }

  static func normalizedBase(_ raw: String) -> URL? {
    var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    if !text.contains("://") { text = "http://" + text }
    while text.hasSuffix("/") { text.removeLast() }
    return URL(string: text)
  }

  /// Memory store base URL: same host as Ollama, port 5035.
  static func memoryBase(from ollama: URL) -> URL? {
    guard var components = URLComponents(url: ollama, resolvingAgainstBaseURL: false),
      let host = components.host, !host.isEmpty
    else { return nil }
    components.port = 5035
    components.path = ""
    components.query = nil
    components.fragment = nil
    return components.url
  }

  /// A plain spoken name for a model id, for the picker. The raw
  /// id always leads; the note after it just says which one it is.
  static func displayName(for model: String) -> String {
    switch model {
    case defaultModel: return "\(model), the everyday model"
    case legacyMainModel: return "\(model), the larger model"
    case rollbackModel: return "\(model), the older model"
    default: return model
    }
  }

  private enum Keys {
    static let pcAddress = "settings.pcAddress"
    static let lanAddress = "settings.lanAddress"
    static let model = "settings.model"
    static let providerMode = "settings.providerMode"
    static let openRouterModel = "settings.openRouterModel"
    static let openRouterEndpoint = "settings.openRouterEndpoint"
    static let autoReadAloud = "settings.autoReadAloud"
    static let speechRatePercent = "settings.speechRatePercent"
    static let brailleCleanFormatting = "settings.brailleCleanFormatting"
    static let numCtx = "settings.numCtx"
    static let standingInstructions = "settings.standingInstructions"
    static let chatSummarySync = "settings.chatSummarySync"
  }
}
