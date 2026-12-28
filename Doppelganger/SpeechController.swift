import AVFoundation
import Foundation

/// Read-aloud for replies: the iPhone's built-in speech, at the
/// system default voice. The rate follows the same mapping Blind
/// Sight uses for Kita's 65 percent VoiceOver speaking rate
/// (UserDefaults "speech.ratePercent", default 65, read fresh on
/// every utterance).
///
/// Speech is always under his hand: a Read aloud button starts it,
/// the auto-read setting (default off) is the only thing that can
/// start it unasked, a Stop speaking control is offered whenever
/// speech is running, and the chat stops speech the moment he does
/// anything else — send, dictate, navigate — so it never talks over
/// VoiceOver while he is moving around.
@MainActor
final class SpeechController: NSObject, ObservableObject {
  @Published private(set) var isSpeaking = false
  /// The message currently being read, so its row can offer Stop.
  @Published private(set) var speakingMessageID: String?

  private let synthesizer = AVSpeechSynthesizer()

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  func speak(_ text: String, messageID: String?) {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    synthesizer.stopSpeaking(at: .immediate)
    let utterance = AVSpeechUtterance(string: trimmed)
    let percent = UserDefaults.standard.object(forKey: "speech.ratePercent") as? Int ?? 65
    utterance.rate = Float(min(max(percent, 10), 100)) / 100
    speakingMessageID = messageID
    isSpeaking = true
    synthesizer.speak(utterance)
  }

  func stop() {
    synthesizer.stopSpeaking(at: .immediate)
    isSpeaking = false
    speakingMessageID = nil
  }
}

extension SpeechController: AVSpeechSynthesizerDelegate {
  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    Task { @MainActor [weak self] in
      guard let self, !synthesizer.isSpeaking else { return }
      self.isSpeaking = false
      self.speakingMessageID = nil
    }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    Task { @MainActor [weak self] in
      self?.isSpeaking = false
      self?.speakingMessageID = nil
    }
  }
}
