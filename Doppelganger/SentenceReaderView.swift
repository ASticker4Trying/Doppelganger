import SwiftUI

/// Braille reading mode for one reply (feature 11): the reply
/// split into sentences, one accessibility element each, with
/// Previous / Next sentence buttons that move VoiceOver focus —
/// and with it the braille display — sentence by sentence. The
/// same follow-along shape as Bat Box's timed lyrics: separate
/// elements, a focus state, and buttons that walk it.
struct SentenceReaderView: View {
  let text: String
  @Environment(\.dismiss) private var dismiss
  @AccessibilityFocusState private var focusedSentence: Int?
  @State private var current = 0
  @State private var didLandFocus = false

  private var sentences: [String] {
    var found: [String] = []
    text.enumerateSubstrings(
      in: text.startIndex..<text.endIndex,
      options: [.bySentences, .localized]
    ) { substring, _, _, _ in
      if let substring {
        let trimmed = substring.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { found.append(trimmed) }
      }
    }
    return found.isEmpty ? [text] : found
  }

  var body: some View {
    NavigationStack {
      VStack(spacing: 0) {
        ScrollView {
          VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(sentences.enumerated()), id: \.offset) { index, sentence in
              Text(sentence)
                .fontWeight(index == current ? .semibold : .regular)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityFocused($focusedSentence, equals: index)
            }
          }
          .padding()
        }
        HStack(spacing: 16) {
          Button {
            step(by: -1)
          } label: {
            Label("Previous sentence", systemImage: "backward.fill")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.bordered)
          .disabled(current <= 0)
          .accessibilityLabel("Previous sentence")
          Button {
            step(by: 1)
          } label: {
            Label("Next sentence", systemImage: "forward.fill")
              .frame(maxWidth: .infinity)
          }
          .buttonStyle(.bordered)
          .disabled(current >= sentences.count - 1)
          .accessibilityLabel("Next sentence")
        }
        .padding()
        Text("Sentence \(current + 1) of \(sentences.count)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.bottom, 8)
          .accessibilityLabel("Sentence \(current + 1) of \(sentences.count)")
      }
      .navigationTitle("Read by sentences")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
      .onAppear {
        guard !didLandFocus else { return }
        didLandFocus = true
        DispatchQueue.main.async {
          focusedSentence = 0
        }
      }
    }
  }

  private func step(by delta: Int) {
    let next = min(max(current + delta, 0), sentences.count - 1)
    current = next
    focusedSentence = next
  }
}
