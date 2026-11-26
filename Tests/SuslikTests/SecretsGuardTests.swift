import Foundation
import Testing

/// Settings ▸ Secrets is built from a few shared pieces inside the standard grouped Form: one status mark
/// (SecretsBadge), one key row (SecretKeyRow), one sheet layout (SecretsSheet), one answer bar (SecretsStatusBar).
/// This fails when a page draws its own box, mark, key row or sheet, and when anything in the Secrets code could leak
/// a typed value: logging, the pasteboard, or a plain text field for a secret value. feature: secrets.keys
@Suite struct SecretsGuardTests {
  static let owners = ["struct SecretsBadge: View", "struct SecretKeyRow: View", "struct SecretsSheet<", "struct SecretsStatusBar: View"]
  /// Drawing of its own: boxes, glass, materials, colour fills.
  static let shapes = ["RoundedRectangle(", "Capsule(", ".glassEffect(", ".background(", "Material", ".fill("]
  /// A state's symbols (only SecretsBadge and the bar draw them).
  static let marks = ["checkmark.circle.fill", "exclamationmark.triangle.fill", "exclamationmark.circle.fill", "circle.dashed"]

  static func files() throws -> [(String, [String])] {
    try SelectionSummaryGuardTests.swiftFiles().filter { $0.lastPathComponent.hasPrefix("Secrets") || $0.lastPathComponent == "MacKey.swift" }
      .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
  }

  /// Whether line [i] is inside one of the shared pieces (from its `struct` line to the next top-level `}`).
  static func inside(_ lines: [String], _ i: Int, _ names: [String] = owners) -> Bool {
    guard let start = lines[..<i].lastIndex(where: { l in names.contains(where: l.contains) }) else { return false }
    return !lines[start..<i].contains { $0 == "}" }
  }

  @Test func onePieceOfEach() throws {
    let files = try Self.files()
    #expect(files.map(\.0).sorted() == ["MacKey.swift", "SecretsPages.swift", "SecretsPieces.swift", "SecretsSettings.swift"])
    var own: [String] = []
    var definitions = 0
    for (name, lines) in files {
      for (i, l) in lines.enumerated() {
        if Self.owners.contains(where: l.contains) { definitions += 1; continue }
        let code = l.components(separatedBy: "//").first ?? l
        if (Self.shapes + Self.marks).contains(where: code.contains), !Self.inside(lines, i) {
          own.append("\(name):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))")
        }
        // A key's last 4 are shown in one place.
        if code.contains("····"), !Self.inside(lines, i, ["struct SecretKeyRow: View"]) { own.append("\(name):\(i + 1): last 4 outside SecretKeyRow") }
      }
    }
    #expect(definitions == Self.owners.count)
    #expect(own.isEmpty, "Use SecretsBadge, SecretKeyRow, SecretsSheet or SecretsStatusBar:\n\(own.joined(separator: "\n"))")
    // Every sheet is a SecretsSheet, and the pages list keys with SecretKeyRow.
    let settings = try #require(files.first { $0.0 == "SecretsSettings.swift" }?.1).joined(separator: "\n")
    let sheets = settings.components(separatedBy: "\nstruct ").filter { $0.hasPrefix("SetUpMacSheet") || $0.contains("Sheet: View") }
    #expect(sheets.count == 6, "the six sheets")
    for s in sheets { #expect(s.contains("SecretsSheet("), "\(s.prefix(30)) uses SecretsSheet") }
    let pages = try #require(files.first { $0.0 == "SecretsPages.swift" }?.1).joined(separator: "\n")
    #expect(pages.components(separatedBy: "SecretKeyRow(secret:").count - 1 == 3, "API keys, the Google client, each Slack workspace's keys")
    #expect(!pages.contains("SecureField(") && !pages.contains("SecretEntry("), "values are typed only in a sheet")
  }

  @Test func nothingLeaksATypedValue() throws {
    var leaks: [String] = []
    let kit = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Sources/SuslikKit/Secrets.swift")
    let all = try Self.files() + [("Secrets.swift (kit)", try String(contentsOf: kit, encoding: .utf8).components(separatedBy: "\n"))]
    for (name, lines) in all {
      for (i, l) in lines.enumerated() {
        let code = l.components(separatedBy: "//").first ?? l
        for bad in ["print(", "NSLog(", "os_log(", "Logger(", "debugPrint(", "dump(", "NSPasteboard", "UserDefaults", "@AppStorage", "@SceneStorage"]
        where code.contains(bad) {
          leaks.append("\(name):\(i + 1): \(bad)")
        }
      }
    }
    #expect(leaks.isEmpty, "\(leaks.joined(separator: "\n"))")
    // Secret values are typed into secure fields only, with no autofill content type and the field emptied when the
    // sheet goes away.
    let settings = try #require(Self.files().first { $0.0 == "SecretsSettings.swift" }?.1)
    let fields = settings.filter { $0.contains("text: $entry.value") || $0.contains("text: $token.value") || $0.contains("text: $client") || $0.contains("$card.cvc") }
    #expect(fields.count == 5)
    #expect(fields.allSatisfy { $0.contains("SecureField(") })
    #expect(settings.filter { $0.contains(".onDisappear {") && ($0.contains("clear") ) }.count >= 3)
  }
}
