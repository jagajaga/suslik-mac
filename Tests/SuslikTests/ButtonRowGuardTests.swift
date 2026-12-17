import Foundation
import Testing

/// Buttons side by side in the Circles family's views go in a ButtonRow, which keeps each at its full size: a bare
/// HStack short of room squeezed the new Suslik's "Choose Who It Belongs To" to 5.5 points each side of its label beside
/// Dismiss's 13 (the Mac at 900 points wide). A row of buttons drawn in an HStack of its own fails here. The ones
/// below were there before ButtonRow; the count only goes down (move one to ButtonRow and lower it).
/// feature: peers.pair
@Suite struct ButtonRowGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

  /// The rows of buttons each file draws itself, at most.
  static let allowed = [
    "Sources/SuslikUI/AsksViews.swift": 2,  // an ask card's Send / Remember / Edit / Deny; FlowButtons
    "Sources/SuslikUI/CirclesViews.swift": 5,  // Add a Device / Recover; a circle's and a trip's buttons; Delete / Save
    "Sources/SuslikUI/GenesisViews.swift": 0,
    "Sources/SuslikUI/PeersViews.swift": 0,
    "Sources/Suslik/Sections/AsksView.swift": 0,
    "iOS/App/CirclesScreens.swift": 0,
  ]

  /// The body of each `name … {` block in the text, its braces matched.
  static func blocks(_ name: String, in s: String) -> [Substring] {
    var out: [Substring] = []
    var from = s.startIndex
    while let r = s.range(of: #"\b\#(name)\b[^{\n]*\{"#, options: .regularExpression, range: from..<s.endIndex) {
      var depth = 1, i = r.upperBound
      while depth > 0, i < s.endIndex {
        if s[i] == "{" { depth += 1 } else if s[i] == "}" { depth -= 1 }
        i = s.index(after: i)
      }
      out.append(s[r.upperBound..<i])
      from = r.upperBound
    }
    return out
  }

  /// The rows of buttons a file lays out itself: an HStack holding two buttons or more, or a ViewThatFits whose rows
  /// hold buttons (or a `buttons` / `actions` of them).
  static func rows(_ s: String) -> Int {
    let buttons = { (b: Substring) in String(b).matches(of: #/\bButton\b/#).count }
    let stacks = blocks("HStack", in: s).filter { buttons($0) >= 2 }.count
    let fits = blocks("ViewThatFits", in: s).filter {
      $0.contains("HStack") && (buttons($0) > 0 || $0.contains("{ buttons }") || $0.contains("{ actions }"))
    }.count
    return stacks + fits
  }

  @Test func buttonsSideBySideAreAButtonRow() throws {
    for (file, most) in Self.allowed.sorted(by: { $0.key < $1.key }) {
      let text = try String(contentsOf: Self.root.appendingPathComponent(file), encoding: .utf8)
      let n = Self.rows(text)
      #expect(n <= most, "\(file): \(n) rows of buttons in an HStack of their own (at most \(most)): put them in a ButtonRow")
      if n < most { Issue.record("\(file): \(n) rows of buttons now, fewer than \(most): lower its count here") }
    }
  }

  /// The rule tells a row it draws itself from a ButtonRow's.
  @Test func theRuleTellsTheRows() {
    #expect(Self.rows("HStack { Button(\"A\") {}; Button(\"B\") {} }") == 1)
    #expect(Self.rows("HStack(spacing: 8) {\n  Button { a() } label: { Text(\"A\") }\n  Button { b() } label: { Text(\"B\") }\n}") == 1)
    #expect(Self.rows("ViewThatFits(in: .horizontal) {\n  HStack { actions }\n  VStack { actions }\n}") == 1)
    #expect(Self.rows("ButtonRow {\n  Button(\"A\") {}\n  Button(\"B\") {}\n}") == 0)
    #expect(Self.rows("ButtonRow { actions }") == 0)
    #expect(Self.rows("HStack { Text(\"A\"); Button(\"B\") {} }") == 0)
    #expect(Self.rows("ViewThatFits(in: .horizontal) { HStack { digits; code } }") == 0)
  }
}
