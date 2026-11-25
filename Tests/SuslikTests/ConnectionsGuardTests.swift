import Foundation
import Testing

/// Settings ▸ Connections is built from the shared pieces of Settings inside the standard grouped Form: SecretsBadge for
/// every state, SecretsSheet for every sheet, PairQR for the Telegram code. This fails when its files draw their own
/// box, mark or code, and when anything in them (or the kit's) could leak what passes through: a token, a password, a
/// Google code. feature: connect.list
@Suite struct ConnectionsGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  static func files() throws -> [(String, [String])] {
    try SelectionSummaryGuardTests.swiftFiles().filter { $0.lastPathComponent.hasPrefix("Connections") }
      .map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8).components(separatedBy: "\n")) }
  }

  static func kit() throws -> [(String, [String])] {
    try ["Connections.swift", "ConnectLoopback.swift"].map { name in
      ("\(name) (kit)", try String(contentsOf: root.appendingPathComponent("Sources/SuslikKit/\(name)"), encoding: .utf8).components(separatedBy: "\n"))
    }
  }

  @Test func builtFromTheSharedPieces() throws {
    let files = try Self.files()
    #expect(files.map(\.0).sorted() == ["ConnectionsSettings.swift", "ConnectionsSheets.swift"])
    var own: [String] = []
    for (name, lines) in files {
      for (i, l) in lines.enumerated() {
        let code = l.components(separatedBy: "//").first ?? l
        if (SecretsGuardTests.shapes + SecretsGuardTests.marks + ["CIFilter", "qrCodeGenerator", "CGContext("]).contains(where: code.contains) {
          own.append("\(name):\(i + 1): \(l.trimmingCharacters(in: .whitespaces))")
        }
      }
    }
    #expect(own.isEmpty, "Use SecretsBadge, SecretsSheet or PairQR:\n\(own.joined(separator: "\n"))")
    // Every sheet is a SecretsSheet; the Telegram code is a PairQR.
    let sheets = try #require(files.first { $0.0 == "ConnectionsSheets.swift" }?.1).joined(separator: "\n")
      .components(separatedBy: "\nstruct ").filter { $0.contains("ConnectSheet: View") }
    #expect(sheets.count == 4, "Google, WhatsApp, Telegram, the bot")
    for s in sheets { #expect(s.contains("SecretsSheet("), "\(s.prefix(30)) uses SecretsSheet") }
    #expect(sheets.contains { $0.contains("PairQR(matrix:") })
  }

  @Test func nothingLeaksWhatPassesThrough() throws {
    var leaks: [String] = []
    for (name, lines) in try Self.files() + Self.kit() {
      for (i, l) in lines.enumerated() {
        let code = l.components(separatedBy: "//").first ?? l
        for bad in ["print(", "NSLog(", "os_log(", "Logger(", "debugPrint(", "dump(", "NSPasteboard", "UserDefaults", "@AppStorage", "@SceneStorage"]
        where code.contains(bad) {
          leaks.append("\(name):\(i + 1): \(bad)")
        }
      }
    }
    #expect(leaks.isEmpty, "\(leaks.joined(separator: "\n"))")
    // The bot's token and the Telegram password are typed into secure fields only, emptied when the sheet goes away;
    // the WhatsApp sign-in's cookies live in memory only.
    let sheets = try #require(Self.files().first { $0.0 == "ConnectionsSheets.swift" }?.1)
    let fields = sheets.filter { $0.contains("text: $token.value") || $0.contains("text: $password.value") }
    #expect(fields.count == 2 && fields.allSatisfy { $0.contains("SecureField(") })
    #expect(sheets.filter { $0.contains(".onDisappear {") && $0.contains(".clear()") }.count == 2)
    #expect(sheets.contains { $0.contains("websiteDataStore = .nonPersistent()") })
    #expect(!sheets.contains { $0.contains("WKWebsiteDataStore.default()") })
  }
}
