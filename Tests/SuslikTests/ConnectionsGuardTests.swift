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
    // ConnectExtensions.swift: the extension sheet's calls (sign-in values, the loopback's code) pass through it too.
    try ["Connections.swift", "ConnectLoopback.swift", "HistoryImport.swift", "ConnectMore.swift", "ConnectBundled.swift", "GoogleSetup.swift",
         "ConnectorApproval.swift", "ConnectExtensions.swift"].map { name in
      ("\(name) (kit)", try String(contentsOf: root.appendingPathComponent("Sources/SuslikKit/\(name)"), encoding: .utf8).components(separatedBy: "\n"))
    }
  }

  /// A connector on the Memory page is a MemorySourceRow like the other sources (badge, progress line, one button), not a
  /// control of its own: its switch stays in its sheet.
  @Test func aConnectorSourceIsARowLikeTheOthers() throws {
    let parts = try String(contentsOf: Self.root.appendingPathComponent("Sources/SuslikUI/MemoryParts.swift"), encoding: .utf8)
    #expect(!parts.contains("ConnectorMemorySwitch") && !parts.contains("Toggle("))
    #expect(parts.contains("Button(\"Pause\")") && parts.contains("Button(\"Resume\")") && parts.contains("Button(\"Import…\")"))
  }

  @Test func builtFromTheSharedPieces() throws {
    let files = try Self.files()
    // ConnectionsExtension.swift: the one row and the one sheet every extension is drawn with (spec §7).
    #expect(files.map(\.0).sorted() == ["ConnectionsAddons.swift", "ConnectionsApproval.swift", "ConnectionsCare.swift", "ConnectionsExtension.swift", "ConnectionsGoogle.swift", "ConnectionsImport.swift",
                                         "ConnectionsMore.swift", "ConnectionsSettings.swift", "ConnectionsSetup.swift", "ConnectionsSheets.swift"])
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
    // Every sheet is a SecretsSheet: the guided Google setup and the bot's, Import My History (Telegram's and WhatsApp's
    // rows open it on their source), the first run's step, the catalog, a connector's form, a proposed connector's
    // approval and his own MCP server's, and every extension's (ExtensionSheet); the Telegram code is a PairQR.
    let all = files.flatMap(\.1).joined(separator: "\n").replacingOccurrences(of: "\npublic struct ", with: "\nstruct ").components(separatedBy: "\nstruct ")
    // Which sheets there may be is ExtensionStandardGuardTests' rule (G8): none beyond the merge base's, ExtensionSheet
    // aside (shrink-only); this list of names was fixed here before it.
    let sheets = all.filter { $0.prefix(while: { $0 != "\n" }).range(of: #"^\w+Sheet: View"#, options: .regularExpression) != nil }
    #expect(sheets.contains { $0.hasPrefix("ExtensionSheet: View") })
    for s in sheets { #expect(s.contains("SecretsSheet("), "\(s.prefix(30)) uses SecretsSheet") }
    // Every row of More connectors, of a proposal waiting for approval and of the step is the shared row
    // (ConnectorRowLayout), as Connections' own are, and so is every extension's (ExtensionRow).
    let rows = all.filter { $0.hasPrefix("MoreConnectorRow: View") || $0.hasPrefix("CustomServerRow: View") || $0.hasPrefix("ConnectSources: View")
      || $0.hasPrefix("ConnectionRow: View") || $0.hasPrefix("ConnectorCatalogSheet: View") || $0.hasPrefix("ConnectorProposalRow: View")
      || $0.hasPrefix("ExtensionRow: View") || $0.hasPrefix("AddonRow: View") || $0.hasPrefix("AddonCreateRow: View") }
    #expect(rows.count == 9)
    for r in rows { #expect(r.contains("ConnectorRowLayout("), "\(r.prefix(30)) uses ConnectorRowLayout") }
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
    let fields = sheets.filter { $0.contains("text: $token.value") || $0.contains("text: $password.value") || $0.contains("text: $key.value")
      || $0.contains("text: $clientSecret.value") }
    // (and a proposed connector's token, typed into its approval sheet)
    #expect(fields.count == 5 && fields.allSatisfy { $0.contains("SecureField(") })
    // A connector's secret fields and his own MCP server's key: secure, sent once (taken, emptied before the call),
    // emptied when the sheet goes away.
    let more = try #require(Self.files().first { $0.0 == "ConnectionsMore.swift" }?.1)
    let secret = more.firstIndex { $0.contains("if f.secret {") }
    #expect(secret.map { more[$0 + 1].contains("SecureField(") } == true)
    #expect(more.filter { $0.contains("text: $value.value") }.allSatisfy { $0.contains("SecureField(") })
    #expect(more.contains { $0.contains("let values = entry.take(fields)") })
    let add = more.joined(separator: "\n").components(separatedBy: "private func add()").last ?? ""
    #expect(add.range(of: "value.clear()")!.lowerBound < add.range(of: "model.addCustom(")!.lowerBound, "emptied before it is sent")
    // A proposed connector's token: emptied before the signed approval goes, and with the sheet.
    let approval = try #require(Self.files().first { $0.0 == "ConnectionsApproval.swift" }?.1).joined(separator: "\n")
    let approve = approval.components(separatedBy: "private func approve()").last ?? ""
    #expect(approve.range(of: "token.clear()")!.lowerBound < approve.range(of: "flow.approve(")!.lowerBound, "emptied before it is sent")
    // the bot's token, the Telegram password and WhatsApp key, a connector's fields, his MCP server's key, Google's
    // client, a proposed connector's token, an extension's sign-in fields and what its sign-in asks for
    #expect(sheets.filter { $0.contains(".onDisappear {") && $0.contains(".clear()") }.count == 7)
    // An extension's values are taken from its form before they are sent, as a connector's are.
    let ext = try #require(Self.files().first { $0.0 == "ConnectionsExtension.swift" }?.1).joined(separator: "\n")
    #expect(ext.contains("let values = entry.take(way.fields)") && ext.contains("let values = entry.take(fields)"))
    #expect(!ext.contains("SecureField("), "its secret fields are the connectors' (ConnectorFieldRow)")
    // The Google client's two fields are emptied with the sheet, and saving empties them (GoogleSetupFlow.saveClient).
    #expect(sheets.contains { $0.contains(".onDisappear {") && $0.contains("clientId.clear()") && $0.contains("clientSecret.clear()") })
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

  /// The first run's step goes into each source's existing flow, never a copy: Google through the one entry point its
  /// Connections row uses (where the guided Google setup plugs in), Telegram and WhatsApp through their sheets.
  @Test func theStepUsesTheExistingFlows() throws {
    let files = try Self.files()
    let step = try #require(files.first { $0.0 == "ConnectionsSetup.swift" }?.1).joined(separator: "\n")
    #expect(step.contains("ConnectionRow.connectGoogle(") && step.contains("MoreSheetContent("))
    for copy in ["GoogleConnectSheet(", "GoogleSetupSheet(", "HistoryImportSheet(", "LoopbackListener", "startConnectLogin", "SecureField("] {
      #expect(!step.contains(copy), "the step draws no flow of its own: \(copy)")
    }
    let page = try #require(files.first { $0.0 == "ConnectionsSettings.swift" }?.1).joined(separator: "\n")
    // Both open the guided Google setup through it: the page's row with the router, the step in a sheet of its own.
    #expect(page.contains("ConnectionRow.connectGoogle(c)") && step.contains("ConnectionRow.connectGoogle(c) { sheet = .google($0) }"))
  }

  /// A WhatsApp backup key pasted into Settings ▸ Secrets as WhatsApp shows it (groups, line breaks) is checked as it is
  /// sent: its hex characters, without the separators (ConnectFormat.secretValue), on the Mac and the iPhone; and Set on a
  /// phone the server's list lacks still opens its sheet (SecretsOverview.settable). feature: connect.whatsapp
  @Test func aGroupedWhatsAppKeyIsCheckedAsItIsSent() throws {
    for path in ["Sources/SuslikUI/SecretsSettings.swift", "iOS/App/SettingsScreen.swift"] {
      let s = try String(contentsOf: Self.root.appendingPathComponent(path), encoding: .utf8)
      let checks = s.components(separatedBy: "\n").filter { $0.contains("SecretFormat.check(") && $0.contains("secret.pattern") }
      #expect(!checks.isEmpty, "\(path): its key check")
      for line in checks { #expect(line.contains("SecretFormat.check(ConnectFormat.secretValue(key: secret.key, entry.value)"), "\(path): \(line)") }
      #expect(!s.contains("o.key(k)") && !s.contains("overview?.key(key)"), "\(path): Set opens what settable gives")
    }
  }

  /// His add-ons are drawn with the connectors' pieces: their rows are the shared row, their sheet the connector's
  /// (MoreConnectorSheet) and the approval sheet, never a sheet of their own; Remove keeps the notes (no memory choice),
  /// and Roll Back is offered only with an earlier version. feature: connect.list
  @Test func addonsUseTheConnectorsPieces() throws {
    let files = try Self.files()
    let addons = try #require(files.first { $0.0 == "ConnectionsAddons.swift" }?.1).joined(separator: "\n")
    #expect(!addons.contains("SecretsSheet(") && addons.range(of: #"struct \w+Sheet\b"#, options: .regularExpression) == nil, "no sheet of its own")
    #expect(addons.contains("ConnectorRowLayout(") && addons.contains("ConnectorProposalRow(") && addons.contains("MoreSheetContent("))
    #expect(addons.contains("ConnectorChanges.remove(c)") && !addons.contains("forget"))
    #expect(addons.contains("if addon.previous != nil { Button(\"Roll Back…\")"))
    let more = try #require(files.first { $0.0 == "ConnectionsMore.swift" }?.1).joined(separator: "\n")
    #expect(more.contains("AddonDetails(connector: c, addon: addon"))
    let approval = try #require(files.first { $0.0 == "ConnectionsApproval.swift" }?.1).joined(separator: "\n")
    #expect(approval.contains("addonPart(p, a)") && approval.contains("AddonCheck(review: a)"))
  }
}
