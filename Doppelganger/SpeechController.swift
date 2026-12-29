import AVFoundation
import Foundation

/// Read-aloud for replies: the iPhone's built-in speech, at the
/// system default voice. The rate is Doppelganger's own setting
/// (audit finding 5: build 1 read a UserDefaults key in Blind
/// Sight's sandbox, which it could never see, and mapped percent
/// straight onto AVSpeech's scale). The mapping here is honest:
/// 50 percent = AVSpeech's normal 0.5, so 65 percent lands at
/// 0.65 — the speed Kita's 65 percent VoiceOver rate refers to.
///
/// Speech is always under his hand: a Read aloud button starts it,
/// the auto-read setting (default off) is the only thing that can
/// start it unasked, a Stop speaking control is offered whenever
/// speech is running, and the chat stops speech the moment he does
/// anything else — send, dictate, navigate — so it never talks over
/// VoiceOver while he is moving around. What it speaks is the
/// cleaned text (audit finding 3), never raw markdown.
@MainActor
final class SpeechController: NSObject, ObservableObject {
  @Published private(set) var isSpeaking = false
  /// The message currently being read, so its row can offer Stop.
  @Published private(set) var speakingMessageID: String?

  /// Doppelganger's speaking-rate percent, supplied by the store
  /// (SettingsStore.speechRatePercent).
  var ratePercentProvider: () -> Int = { 65 }

  /// Called when an utterance finishes on its own — never when he
  /// stops it. The voice conversation loop listens for this.
  var onSpeechFinished: (() -> Void)?

  private let synthesizer = AVSpeechSynthesizer()

  override init() {
    super.init()
    synthesizer.delegate = self
  }

  func speak(_ text: String, messageID: String?) {
    let trimmed = TextClean.plain(text).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return }
    synthesizer.stopSpeaking(at: .immediate)
    // Dictation leaves the audio session in .playAndRecord; put it
    // back to playback before speaking (audit: dictation's
    // audio-session after-effects).
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.playback, mode: .default)
    try? session.setActive(true, options: [])
    let utterance = AVSpeechUtterance(string: trimmed)
    let percent = min(max(ratePercentProvider(), 10), 100)
    utterance.rate = min(max(0.5 * Float(percent) / 50, 0.05), 1.0)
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
      self.onSpeechFinished?()
    }
  }

  nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
    Task { @MainActor [weak self] in
      self?.isSpeaking = false
      self?.speakingMessageID = nil
    }
  }
}
