import SwiftUI

/// Braille reading mode for one reply (feature 11): the reply
/// split into sentences, one accessibility element each, with
/// Previous / Next sentence buttons that move VoiceOver focus —
/// and with it the braille display — sentence by sentence. The
/// same follow-along shape as Bat Box's timed lyrics: separate
/// elements, a focus state, and buttons that walk it.
///
/// Build 2 (audit finding 20): the text is cleaned of markdown
/// first (finding 3), the split is computed once instead of on
/// every render, and the splitter merges the fragments it used to
/// break on — decimals and abbreviations.
struct SentenceReaderView: View {
  let text: String
  @Environment(\.dismiss) private var dismiss
  @AccessibilityFocusState private var focusedSentence: Int?
  @State private var current = 0
  @State private var didLandFocus = false
  @State private var sentences: [String] = []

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
                .onAppear {
                  // The first sentence claims focus from its own
                  // appearance too, not only from the async hop
                  // below (build 4, audit finding 7).
                  if index == 0, !didLandFocus {
                    didLandFocus = true
                    focusedSentence = 0
                  }
                }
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
        Text("Sentence \(current + 1) of \(max(sentences.count, 1))")
          .font(.caption)
          .foregroundStyle(.secondary)
          .padding(.bottom, 8)
          .accessibilityLabel("Sentence \(current + 1) of \(max(sentences.count, 1))")
      }
      .navigationTitle("Read by sentences")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .confirmationAction) {
          Button("Done") { dismiss() }
        }
      }
      .onAppear {
        if sentences.isEmpty {
          sentences = SentenceSplit.sentences(of: TextClean.plain(text))
        }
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
