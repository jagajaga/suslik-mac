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
    try ["Connections.swift", "ConnectLoopback.swift", "HistoryImport.swift"].map { name in
      ("\(name) (kit)", try String(contentsOf: root.appendingPathComponent("Sources/SuslikKit/\(name)"), encoding: .utf8).components(separatedBy: "\n"))
    }
  }

  @Test func builtFromTheSharedPieces() throws {
    let files = try Self.files()
    #expect(files.map(\.0).sorted() == ["ConnectionsImport.swift", "ConnectionsSettings.swift", "ConnectionsSheets.swift"])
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
    // Every sheet is a SecretsSheet: Google's and the bot's, and Import My History (Telegram's and WhatsApp's rows open
    // it on their source); the Telegram code is a PairQR.
    let all = files.flatMap(\.1).joined(separator: "\n").replacingOccurrences(of: "\npublic struct ", with: "\nstruct ").components(separatedBy: "\nstruct ")
    let sheets = all.filter { $0.contains("ConnectSheet: View") || $0.hasPrefix("HistoryImportSheet: View") }
    #expect(sheets.count == 3, "Google, the bot, Import My History")
    for s in sheets { #expect(s.contains("SecretsSheet("), "\(s.prefix(30)) uses SecretsSheet") }
    #expect(sheets.contains { $0.hasPrefix("HistoryImportSheet") && $0.contains("PairQR(matrix:") })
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
    // The bot's token, the Telegram cloud password and the WhatsApp key are typed into secure fields only, emptied when
    // the sheet goes away; the WhatsApp sign-in's cookies live in memory only.
    let sheets = try Self.files().flatMap(\.1)
    let fields = sheets.filter { $0.contains("text: $token.value") || $0.contains("text: $password.value") || $0.contains("text: $key.value") }
    #expect(fields.count == 3 && fields.allSatisfy { $0.contains("SecureField(") })
    #expect(sheets.filter { $0.contains(".onDisappear {") && $0.contains(".clear()") }.count == 2)
    #expect(sheets.contains { $0.contains(".onDisappear {") && $0.contains("password.clear()") && $0.contains("key.clear()") })
    #expect(sheets.contains { $0.contains("websiteDataStore = .nonPersistent()") })
    #expect(!sheets.contains { $0.contains("WKWebsiteDataStore.default()") })
  }

  /// Telegram is its QR code (and login link) only: nothing in the app or the kit asks for, or sends, a phone number or
  /// a login code; the server has no such route any more. feature: connect.telegram
  @Test func noPhoneNumberOrLoginCode() throws {
    var found: [String] = []
    for (name, lines) in try Self.files() + Self.kit() {
      for (i, l) in lines.enumerated() {
        let code = l.components(separatedBy: "//").first ?? l
        for bad in ["telegram/code", "sendTelegramCode", "telegramCode", "telegramPhone", "\"method\"", "\"phone\"", ".telephoneNumber",
                    "Phone Number", "Login code"] where code.contains(bad) {
          found.append("\(name):\(i + 1): \(bad)")
        }
      }
    }
    #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
  }

  /// WhatsApp's backup is read through Google's Android sign-in (EmbeddedSetup, in a web view), never the Gmail sign-in
  /// with a Drive scope; and its key is never skipped. feature: connect.whatsapp
  @Test func whatsAppSignsInAsAnAndroidPhone() throws {
    let kit = try #require(Self.kit().first { $0.0.hasPrefix("HistoryImport.swift") }?.1).joined(separator: "\n")
    for bad in ["LoopbackListener", "sendGoogleCode", "redirectUri", "drive", "\"google\", ["] { #expect(!kit.contains(bad), "\(bad)") }
    #expect(kit.contains("WhatsAppSignIn.setupURL") && kit.contains("whatsappKey"))
    let view = try #require(Self.files().first { $0.0 == "ConnectionsImport.swift" }?.1).joined(separator: "\n")
    #expect(view.contains("GoogleSignInView(url:") && !view.contains("LoopbackListener"))
    #expect(!view.lowercased().contains("skip"), "no way round the key")
  }
}
