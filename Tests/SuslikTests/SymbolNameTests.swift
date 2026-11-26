import AppKit
import Foundation
import Testing

/// Every SF Symbol the app names exists: a name the system does not know draws nothing, and the row or button shows a
/// hole where its icon goes ("Voices to Name" had none: Looks run 43967703110, 29-voices).
@Suite struct SymbolNameTests {
  @Test func everyNamedSymbolExists() throws {
    let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/Suslik")
    let pattern = try NSRegularExpression(pattern: #"(?:systemImage|systemName|systemSymbolName):\s*"([a-z0-9.]+)""#)
    var names: [String: String] = [:]
    let files = [sources, sources.deletingLastPathComponent().appendingPathComponent("SuslikUI")].flatMap {
      FileManager.default.enumerator(at: $0, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
    }
    for file in files where file.pathExtension == "swift" {
      let text = try String(contentsOf: file, encoding: .utf8)
      for m in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
        if let r = Range(m.range(at: 1), in: text) { names[String(text[r])] = file.lastPathComponent }
      }
    }
    #expect(names.count > 50, "found \(names.count) symbol names under \(sources.path)")
    for (name, file) in names.sorted(by: { $0.key < $1.key }) {
      #expect(NSImage(systemSymbolName: name, accessibilityDescription: nil) != nil, "\(name) in \(file)")
    }
  }
}
