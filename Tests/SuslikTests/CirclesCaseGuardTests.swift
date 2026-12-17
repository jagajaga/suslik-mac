import Foundation
import Testing

/// Circles, Asks and Connected Susliks write their words in one case, as the Mac does: a button, a menu item or an
/// action names a command in title case ("Mark as Verified", "Choose Who It Belongs To"), and a section's heading reads
/// as a sentence ("Safety number", "If your server is taken over"). Found as "Matches" beside "Ask their Suslik…"
/// buttons and title-case headings over sentence-case ones on the same pages. A literal in the other case fails here.
/// feature: peers.pair
@Suite struct CirclesCaseGuardTests {
  /// The screens of circles and peers, shared and the Mac's and iPhone's own.
  static let files = [
    "Sources/SuslikUI/AsksViews.swift", "Sources/SuslikUI/CirclesViews.swift", "Sources/SuslikUI/GenesisViews.swift",
    "Sources/SuslikUI/PeersViews.swift", "Sources/Suslik/Sections/AsksView.swift", "iOS/App/CirclesScreens.swift",
  ]
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

  /// Short words a title keeps in lower case unless they start or end it.
  static let small: Set<String> = ["a", "an", "the", "and", "or", "of", "to", "in", "on", "at", "for", "by", "with", "as",
                                   "but", "nor"]
  /// Names a sentence keeps capitalised.
  static let names: Set<String> = ["Suslik", "Susliks", "iPhone", "Mac", "Asks", "Me", "I"]

  /// A literal's words, without interpolations and the punctuation around them.
  static func words(_ s: String) -> [String] {
    s.replacingOccurrences(of: #"\\\([^)]*\)"#, with: " ", options: .regularExpression)
      .split(whereSeparator: { $0 == " " || $0 == "/" })
      .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "…:.,?!()\"'")) }
      .filter { $0.first?.isLetter == true }
  }

  static func isTitle(_ s: String) -> Bool {
    let w = words(s)
    return w.indices.allSatisfy { i in
      if i > 0, i < w.count - 1, small.contains(w[i].lowercased()) { return w[i] == w[i].lowercased() }
      return w[i].first?.isUppercase == true || names.contains(w[i])
    }
  }

  static func isSentence(_ s: String) -> Bool {
    let w = words(s)
    return w.indices.allSatisfy { i in
      i == 0 ? w[i].first?.isUppercase == true : (names.contains(w[i]) || w[i].first?.isUppercase != true)
    }
  }

  static let commands = [#"Button\("((?:[^"\\]|\\.)*)""#, #"Label\("((?:[^"\\]|\\.)*)", systemImage"#,
                         #"label: \{ Text\("((?:[^"\\]|\\.)*)"\)"#, #"action: String\(localized: "((?:[^"\\]|\\.)*)""#]
  static let headings = [#"MemoryHeading\(String\(localized: "((?:[^"\\]|\\.)*)""#]

  static func literals(_ src: String, _ patterns: [String]) -> [String] {
    patterns.flatMap { p -> [String] in
      let re = try! NSRegularExpression(pattern: p)
      return re.matches(in: src, range: NSRange(src.startIndex..., in: src)).compactMap {
        Range($0.range(at: 1), in: src).map { String(src[$0]) }
      }
    }
  }

  @Test func commandsAreTitleCaseAndHeadingsSentenceCase() throws {
    var commands = 0, headings = 0, wrong: [String] = []
    for f in Self.files {
      let src = try String(contentsOf: Self.root.appendingPathComponent(f), encoding: .utf8)
      for s in Self.literals(src, Self.commands) {
        commands += 1
        if !Self.isTitle(s) { wrong.append("\(f): a command in sentence case: \"\(s)\"") }
      }
      for s in Self.literals(src, Self.headings) {
        headings += 1
        if !Self.isSentence(s) { wrong.append("\(f): a heading in title case: \"\(s)\"") }
      }
    }
    #expect(commands > 15 && headings > 4, "the screens' literals: \(commands) commands, \(headings) headings")
    #expect(wrong.isEmpty, "\(wrong.joined(separator: "\n"))")
  }

  /// The rule itself: each case is told from the other.
  @Test func theRuleTellsTheCases() {
    #expect(Self.isTitle("Mark as Verified") && Self.isTitle("Choose Who It Belongs To") && Self.isTitle("Ask Their Suslik…"))
    #expect(!Self.isTitle("Mark as verified") && !Self.isTitle("Choose who it belongs to") && !Self.isTitle("Scan The Code"))
    #expect(Self.isSentence("Safety number") && Self.isSentence("Ask their Suslik") && Self.isSentence("Kept on this iPhone"))
    #expect(!Self.isSentence("Safety Number") && !Self.isSentence("If Your Server Is Taken Over"))
  }
}
