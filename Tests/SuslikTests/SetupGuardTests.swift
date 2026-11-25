import Foundation
import Testing

// feature: setup.local_mac
/// The setup screens are built from three shared pieces: one container (SetupCard), one step row (SetupStepRow), one
/// notice (SetupNotice). This fails when a screen draws its own box, glass or step mark, and when anything in the setup
/// code could leak a typed value: logging, the pasteboard, or a plain text field for a key.
@Suite struct SetupGuardTests {
  static let owners = ["struct SetupCard<", "struct SetupNotice: View", "struct PairQR"]
  static let shapes = ["RoundedRectangle(", ".background(", ".glassEffect(", "Material", ".fill(", "Capsule("]
  static let rowOwner = ["struct SetupStepRow: View"]
  static let marks = ["checkmark.circle.fill", "xmark.circle.fill", "circle.dashed", "exclamationmark.octagon.fill"]

  static func files() throws -> [(String, [String])] {
    try SelectionSummaryGuardTests.swiftFiles()
      .filter { $0.lastPathComponent.hasPrefix("Setup") || $0.lastPathComponent == "LocalSetupView.swift" }
      .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
  }

  @Test func onePieceOfEach() throws {
    let files = try Self.files()
    #expect(Set(files.map(\.0)).isSuperset(of: ["SetupParts.swift", "SetupAnswersView.swift", "LocalSetupView.swift"]))
    var own: [String] = []
    var definitions = 0
    for (name, lines) in files {
      for (i, l) in lines.enumerated() {
        if (Self.owners + Self.rowOwner).contains(where: l.contains) { definitions += 1; continue }
        let code = l.components(separatedBy: "//").first ?? l
        if Self.shapes.contains(where: code.contains), !SecretsGuardTests.inside(lines, i, Self.owners) {
          own.append("\(name):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))")
        }
        if Self.marks.contains(where: code.contains), !SecretsGuardTests.inside(lines, i, Self.rowOwner) {
          own.append("\(name):\(i + 1): step mark outside SetupStepRow")
        }
      }
    }
    #expect(definitions >= 3, "SetupCard, SetupNotice and SetupStepRow are defined")
    #expect(own.isEmpty, "Use SetupCard, SetupStepRow or SetupNotice:\n\(own.joined(separator: "\n"))")
  }

  @Test func noSecretLeaves() throws {
    var leaks: [String] = []
    for (name, lines) in try Self.files() {
      for (i, l) in lines.enumerated() {
        let code = l.components(separatedBy: "//").first ?? l
        for bad in ["print(", "NSLog(", "os_log(", "Logger(", "debugPrint(", "dump(", "NSPasteboard", "UserDefaults", "@AppStorage", "@SceneStorage"]
        where code.contains(bad) {
          // The one Copy action (user code and owner sign-in) lives in SetupDoneView.
          if bad == "NSPasteboard" && name == "SetupDoneView.swift" { continue }
          leaks.append("\(name):\(i + 1): \(bad)")
        }
      }
    }
    #expect(leaks.isEmpty, "\(leaks.joined(separator: "\n"))")
    // A key (or a pasted sign-in code) is typed into a secure field only.
    let fields = try Self.files().flatMap { $0.1 }.filter { l in
      let code = l.components(separatedBy: "//").first ?? l
      return code.contains("TextField(") && (code.contains("anthropicKey") || code.contains("openaiKey") || code.contains("pasted"))
    }
    #expect(fields.isEmpty, "keys and codes are SecureFields: \(fields)")
    let secure = try Self.files().flatMap { $0.1 }.filter { $0.contains("SecureField(") }
    #expect(secure.count >= 2, "the key field (all keys) and the pasted code")
  }

  /// SuslikKit's setup messages reach the user (an alert, a failed step): each is `String(localized:)` with Russian in
  /// the catalog, never a bare English literal.
  @Test func setupMessagesAreLocalized() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let dir = root.appendingPathComponent("Sources/SuslikKit/Setup")
    let catalog = try JSONSerialization.jsonObject(with: Data(contentsOf: root.appendingPathComponent("Sources/Suslik/Resources/Localizable.xcstrings"))) as? [String: Any]
    let strings = catalog?["strings"] as? [String: Any] ?? [:]
    let literal = try NSRegularExpression(pattern: #"String\(localized: "((?:[^"\\]|\\.)*)"\)"#)
    var bare: [String] = [], missing: [String] = []
    for url in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) where url.pathExtension == "swift" {
      let lines = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n")
      for (i, l) in lines.enumerated() {
        let code = l.components(separatedBy: "//").first ?? l
        if code.contains("message: \"") { bare.append("\(url.lastPathComponent):\(i + 1)") }
        for m in literal.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
          let key = (code as NSString).substring(with: m.range(at: 1))
          if key.contains("\\(") { continue }  // interpolated: its key has %@ / %lld in place of the values
          let ru = ((strings[key] as? [String: Any])?["localizations"] as? [String: Any])?["ru"]
          if ru == nil { missing.append("\(url.lastPathComponent):\(i + 1): \(key)") }
        }
      }
    }
    #expect(bare.isEmpty, "messages as bare literals:\n\(bare.joined(separator: "\n"))")
    #expect(missing.isEmpty, "no Russian (scripts/strings-ru.py, then scripts/strings.sh):\n\(missing.joined(separator: "\n"))")
  }
}
