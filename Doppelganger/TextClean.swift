import Foundation

/// Render-layer guarantee (audit finding 3): whatever markdown the
/// model sends, what reaches the screen, VoiceOver, the braille
/// display, read-aloud, the sentence reader, copy, and export is
/// clean plain text. SwiftUI's Text does not render markdown from a
/// plain String — it shows the symbols — so they are stripped here,
/// in one place, before anything displays or speaks a reply.
enum TextClean {
  static func plain(_ text: String) -> String {
    var out: [String] = []
    var inFence = false
    for rawLine in text.components(separatedBy: "\n") {
      let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
      if trimmed.hasPrefix("```") {
        inFence = !inFence
        continue
      }
      if inFence {
        out.append(rawLine)
        continue
      }
      var line = rawLine
      // Horizontal rules (---, ***, ___) carry no words.
      let ruleChars = Set(trimmed)
      if trimmed.count >= 3, ruleChars.isSubset(of: Set("-*_")) {
        continue
      }
      // Heading markers.
      if trimmed.hasPrefix("#") {
        let stripped = trimmed.drop(while: { $0 == "#" })
        line = stripped.hasPrefix(" ") ? String(stripped.dropFirst()) : String(stripped)
      }
      // Blockquote marker.
      if line.trimmingCharacters(in: .whitespaces).hasPrefix(">") {
        line = line.replacingOccurrences(of: "> ", with: "")
        if line.hasPrefix(">") { line.removeFirst() }
      }
      // Bullet markers: the words matter, the dash does not.
      let lead = line.trimmingCharacters(in: .whitespaces)
      for marker in ["- ", "* ", "+ ", "• "] where lead.hasPrefix(marker) {
        if let range = line.range(of: marker) {
          line = String(line[range.upperBound...])
        }
        break
      }
      out.append(line)
    }
    var result = out.joined(separator: "\n")
    result = replace(result, pattern: "!\\[([^\\]]*)\\]\\([^)]*\\)", with: "$1")
    result = replace(result, pattern: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1")
    result = replace(result, pattern: "\\*\\*([^*]+)\\*\\*", with: "$1")
    result = replace(result, pattern: "__([^_]+)__", with: "$1")
    result = replace(result, pattern: "\\*([^*\\n]+)\\*", with: "$1")
    result = replace(result, pattern: "~~([^~]+)~~", with: "$1")
    result = result.replacingOccurrences(of: "`", with: "")
    // Collapse runs of blank lines and trailing spaces.
    var cleaned: [String] = []
    var blankRun = 0
    for line in result.components(separatedBy: "\n") {
      let t = line.trimmingCharacters(in: .whitespaces)
      if t.isEmpty {
        blankRun += 1
        if blankRun > 1 { continue }
        cleaned.append("")
      } else {
        blankRun = 0
        cleaned.append(line)
      }
    }
    return cleaned.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private static func replace(_ text: String, pattern: String, with template: String) -> String {
    guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
    let range = NSRange(text.startIndex..<text.endIndex, in: text)
    return regex.stringByReplacingMatches(in: text, range: range, withTemplate: template)
  }
}

/// Sentence splitting for the braille sentence reader (audit
/// finding 20): computed once by the caller, and fragments that
/// .bySentences wrongly splits — decimals ("2. 5 mg"), initials,
/// and common abbreviations ("Dr. Patel") — are merged back.
enum SentenceSplit {
  private static let abbreviations: Set<String> = [
    "dr.", "mr.", "mrs.", "ms.", "st.", "vs.", "e.g.", "i.e.", "etc.",
    "jr.", "sr.", "prof.", "fig.", "no.", "u.s.", "u.k.", "a.m.", "p.m.",
    "approx.", "dept.", "est.", "inc.", "ltd.", "mt.", "ft.",
  ]

  static func sentences(of text: String) -> [String] {
    var raw: [String] = []
    text.enumerateSubstrings(
      in: text.startIndex..<text.endIndex,
      options: [.bySentences, .localized]
    ) { substring, _, _, _ in
      if let substring {
        let trimmed = substring.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { raw.append(trimmed) }
      }
    }
    guard !raw.isEmpty else { return text.isEmpty ? [] : [text] }
    var merged: [String] = []
    for fragment in raw {
      if let last = merged.last, shouldMerge(last: last, next: fragment) {
        merged[merged.count - 1] = last + " " + fragment
      } else {
        merged.append(fragment)
      }
    }
    return merged
  }

  private static func shouldMerge(last: String, next: String) -> Bool {
    let tail = last.split(separator: " ").last.map(String.init) ?? ""
    if abbreviations.contains(tail.lowercased()) { return true }
    // A lone initial: "A." / "J."
    if tail.count == 2, tail.hasSuffix("."), tail.first?.isLetter == true, tail.first?.isUppercase == true {
      return true
    }
    // A decimal split in two: "... 2." + "5 mg ..."
    if last.hasSuffix("."),
      let before = last.dropLast().last, before.isNumber,
      let first = next.first, first.isNumber
    {
      return true
    }
    return false
  }
}
