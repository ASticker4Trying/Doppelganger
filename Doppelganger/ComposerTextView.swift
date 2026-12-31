import SwiftUI
import UIKit

/// The chat composer, backed by a UITextView so Return means Send
/// (build 4, the braille-send item). In Braille Screen Input, a
/// three-finger swipe up issues the Return key. A multiline
/// SwiftUI TextField treats Return as text entry, so the gesture
/// inserted a blank line and nothing sent — and neither .onSubmit
/// (never called for Return in a vertical-axis field) nor
/// .submitLabel (a keyboard label BSI ignores) could change that.
///
/// Here the UITextView delegate intercepts a typed newline and
/// runs the Send button's exact routine, returning false so no
/// newline is inserted. Programmatic text sets — dictation writes
/// into the binding directly — never pass through the delegate,
/// so dictated text can never trip the send: the standing rule
/// "nothing sends until he reviews the text and taps Send"
/// survives intact. Pasted text arrives as one replacement string
/// that is not exactly "\n", so pasted line breaks stay text;
/// only the Return key itself sends.
struct ComposerTextView: UIViewRepresentable {
  @Binding var text: String
  /// The height the SwiftUI side should give the field, reported
  /// as the content grows (one line up to the five-line cap the
  /// old field had; beyond that the text view scrolls).
  @Binding var height: CGFloat
  /// The Send button's routine, guards and all.
  var onSend: () -> Void

  func makeUIView(context: Context) -> UITextView {
    let view = UITextView()
    view.delegate = context.coordinator
    view.returnKeyType = .send
    view.font = UIFont.preferredFont(forTextStyle: .body)
    view.backgroundColor = .clear
    view.isScrollEnabled = false
    view.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
    view.accessibilityLabel = "Message"
    return view
  }

  func updateUIView(_ view: UITextView, context: Context) {
    context.coordinator.onSend = onSend
    if view.text != text {
      // Programmatic set (dictation, the send clearing the
      // field): bypasses the delegate by design.
      view.text = text
    }
    reportHeight(of: view)
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(text: $text, height: $height, onSend: onSend)
  }

  private func reportHeight(of view: UITextView) {
    let fitting = view.sizeThatFits(
      CGSize(width: view.bounds.width > 0 ? view.bounds.width : 200,
             height: CGFloat.greatestFiniteMagnitude))
    let lineHeight = view.font?.lineHeight ?? 20
    let insets = view.textContainerInset.top + view.textContainerInset.bottom
    let cap = ceil(lineHeight * 5) + insets
    // The classic growing-field pattern: scrolling stays off
    // while the field grows (so sizeThatFits measures content),
    // and switches on at the five-line cap.
    view.isScrollEnabled = fitting.height > cap
    let target = min(max(fitting.height, lineHeight + insets), cap)
    if abs(target - height) > 0.5 {
      // Height is SwiftUI state; never write it during a view
      // update pass.
      DispatchQueue.main.async {
        if abs(target - height) > 0.5 { height = target }
      }
    }
  }

  final class Coordinator: NSObject, UITextViewDelegate {
    var text: Binding<String>
    var height: Binding<CGFloat>
    var onSend: () -> Void

    init(text: Binding<String>, height: Binding<CGFloat>, onSend: @escaping () -> Void) {
      self.text = text
      self.height = height
      self.onSend = onSend
    }

    func textView(
      _ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText: String
    ) -> Bool {
      if replacementText == "\n" {
        onSend()
        return false
      }
      return true
    }

    func textViewDidChange(_ textView: UITextView) {
      text.wrappedValue = textView.text ?? ""
      let fitting = textView.sizeThatFits(
        CGSize(width: textView.bounds.width > 0 ? textView.bounds.width : 200,
               height: CGFloat.greatestFiniteMagnitude))
      let lineHeight = textView.font?.lineHeight ?? 20
      let insets = textView.textContainerInset.top + textView.textContainerInset.bottom
      let cap = ceil(lineHeight * 5) + insets
      textView.isScrollEnabled = fitting.height > cap
      let target = min(max(fitting.height, lineHeight + insets), cap)
      if abs(target - height.wrappedValue) > 0.5 {
        height.wrappedValue = target
      }
    }
  }
}
