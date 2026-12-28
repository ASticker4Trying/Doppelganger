import UIKit

/// VoiceOver announcements for state changes that replace what's on
/// screen — a reply landing, a chat saving, speech starting. Kept
/// deliberately quiet: announcements fire on completion, never per
/// streamed token.
enum Announce {
  static func post(_ message: String) {
    UIAccessibility.post(notification: .announcement, argument: message)
  }
}
