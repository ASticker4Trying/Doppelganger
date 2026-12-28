import AVFoundation
import Foundation
import Speech

/// Dictation into the message field: Apple's speech recognizer,
/// adapted from Blind Sight's SpeechInput with the glasses routing
/// removed — this app only ever uses the phone microphone.
/// Partial results stream into the field so he can hear the words
/// land; nothing sends until he reviews the text and taps Send.
@MainActor
final class DictationController: ObservableObject {
  @Published private(set) var isListening = false

  var onPartial: ((String) -> Void)?
  var onFinal: ((String) -> Void)?
  var onError: ((String) -> Void)?

  private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "en-US"))
  private var engine: AVAudioEngine?
  private var request: SFSpeechAudioBufferRecognitionRequest?
  private var task: SFSpeechRecognitionTask?

  static func requestPermissions() async -> Bool {
    let speechOK = await withCheckedContinuation { continuation in
      SFSpeechRecognizer.requestAuthorization { status in
        continuation.resume(returning: status == .authorized)
      }
    }
    guard speechOK else { return false }
    return await withCheckedContinuation { continuation in
      AVAudioApplication.requestRecordPermission { granted in
        continuation.resume(returning: granted)
      }
    }
  }

  func start() {
    guard !isListening else { return }
    guard let recognizer, recognizer.isAvailable else {
      onError?("Speech recognition is not available right now.")
      return
    }
    // The audio session has to allow recording before the engine
    // opens its input; read-aloud uses .playback, so set the
    // session for capture here and let speech reset it later.
    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
      try session.setActive(true, options: [])
    } catch {
      onError?("Could not open the microphone. \(error.localizedDescription)")
      return
    }
    let engine = AVAudioEngine()
    let request = SFSpeechAudioBufferRecognitionRequest()
    request.shouldReportPartialResults = true
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
      request.append(buffer)
    }
    engine.prepare()
    do {
      try engine.start()
    } catch {
      input.removeTap(onBus: 0)
      onError?("Could not start the microphone. \(error.localizedDescription)")
      return
    }
    self.engine = engine
    self.request = request
    isListening = true
    task = recognizer.recognitionTask(with: request) { [weak self] result, error in
      Task { @MainActor [weak self] in
        guard let self else { return }
        if let result {
          let text = result.bestTranscription.formattedString
          if result.isFinal {
            self.stop()
            self.onFinal?(text)
          } else {
            self.onPartial?(text)
          }
        } else if error != nil {
          let wasListening = self.isListening
          self.stop()
          if wasListening {
            self.onError?("I didn't catch that. Please try again.")
          }
        }
      }
    }
  }

  func stop() {
    engine?.stop()
    engine?.inputNode.removeTap(onBus: 0)
    engine = nil
    request?.endAudio()
    request = nil
    task?.cancel()
    task = nil
    isListening = false
  }
}
