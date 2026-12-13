import Foundation
import Testing
@testable import SuslikKit

// feature: contours.review
// feature: contours.edit
// feature: contours.floors
// feature: contours.quote
// feature: statements.edit
/// Memory ▸ Contours is a thin client (docs/CIRCLES.md §15.2): every word on its screens is the server's (`title`,
/// `text`, `empty`, `line`, `label`, `words`). This fails when one of its views writes its own: a string literal in a
/// call that puts words on screen, or a localized string. Symbols' names, probes and ids are not words.
@Suite struct ContoursWordsGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  /// The screens: SuslikUI's Contour* files and the iPhone's screen around them.
  static let files = ["Sources/SuslikUI/ContoursViews.swift", "Sources/SuslikUI/ContourScreens.swift"]
  /// A call that shows its first string literal as words.
  static var words: Regex<AnyRegexOutput> { try! Regex(#"\b(Text|Button|Label|Toggle|TextField|Menu|Picker|Section|navigationTitle|help|accessibilityLabel|confirmationDialog|alert|SecretsSheet\(title:|ContourButtonLabel\(text:|ContourIntro\(text:)\(?\s*"(?!\)")[^"]*[A-Za-z][^"]*""#) }

  @Test func everyWordIsTheServers() throws {
    var own: [String] = []
    for f in Self.files {
      let lines = try String(contentsOf: Self.root.appendingPathComponent(f), encoding: .utf8).components(separatedBy: "\n")
      #expect(lines.count > 100, "\(f) was not read")
      for (i, line) in lines.enumerated() {
        let code = line.components(separatedBy: "//").first ?? ""
        if code.contains(Self.words) || code.contains("String(localized:") || code.contains("LocalizedStringKey") {
          own.append("\(f):\(i + 1): \(line.trimmingCharacters(in: .whitespaces))")
        }
      }
    }
    #expect(own.isEmpty, "Words of the app's own on a Contours screen (take them from the answer's `words`):\n\(own.joined(separator: "\n"))")
  }

  /// Every key a screen reads from `words` is in ContourWords.keys, the list the server is asked to send (and the demo
  /// does, ContoursTests).
  @Test func everyKeyReadIsListed() throws {
    let key = try Regex(#"words\["([A-Za-z]+)"\]|\bw\["([A-Za-z]+)"\]"#)
    var read = Set<String>()
    for f in Self.files {
      let text = try String(contentsOf: Self.root.appendingPathComponent(f), encoding: .utf8)
      for m in text.matches(of: key) { if let k = (m.output[1].substring ?? m.output[2].substring) { read.insert(String(k)) } }
    }
    #expect(read.count > 15, "the scan found \(read.count) keys")
    #expect(read.subtracting(ContourWords.keys).isEmpty, "Not in ContourWords.keys: \(read.subtracting(ContourWords.keys).sorted())")
  }

  /// The guard sees what it is for.
  @Test func theGuardCatchesAWordOfItsOwn() {
    for bad in [#"Text("Contours")"#, #"Button("Save") {}"#, #"Label("Add", systemImage: "plus")"#, #".navigationTitle("Contours")"#,
                #"TextField("Name", text: $n)"#] {
      #expect(bad.contains(Self.words), "\(bad)")
    }
    for fine in [#"Image(systemName: "lock")"#, #"Label(p.words["add"], systemImage: "plus")"#, #"Text(c.name)"#, #".contrastProbe("contour line")"#] {
      #expect(!fine.contains(Self.words), "\(fine)")
    }
  }
}
