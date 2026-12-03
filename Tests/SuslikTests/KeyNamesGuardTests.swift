import AppKit
import Foundation
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// No variable name (`WHATSAPP_DECRYPTION_KEY`) in what Settings ▸ Connections and Settings ▸ Secrets show: the demo
/// server's pages walked as the views word them (names, descriptions, details, the Set buttons, badges, the apply
/// line, refusals), and the words written in those views' files. feature: connect.list, secrets.keys
@MainActor @Suite struct KeyNamesGuardTests {
  static func leaks(_ texts: [String]) -> [String] { texts.filter(KeyNames.hasVariable) }

  @Test func connectionsAndSecretsNameKeysInWords() async throws {
    let demo = DemoBackend(wordDelay: 0)
    var shown: [String] = []
    // Settings ▸ Connections: each row as ConnectionRow words it, and a refusal that names keys.
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    let list = try #require(m.list)
    #expect(list.connections.contains { !$0.needsKeys.isEmpty }, "the demo has a connection that needs a key")
    for c in list.connections {
      shown += [c.title, c.blurb, ConnectionRow.badge(c).text] + c.needsKeys.map(ConnectionRow.setTitle)
      if ConnectionRow.showsDetail(c) { shown.append(c.detail) }
      if let l = m.login(c.id) { shown.append(l.message) }
      if let h = c.history { shown += [h.message, HistoryBadge.badge(h).text] }
    }
    // WhatsApp's phones (feature: connect.whatsapp): each row's words, and another phone's refused sign-in.
    for p in list["whatsapp"]?.phones ?? [] {
      shown += [WhatsAppPhoneRow.title(p), WhatsAppPhoneRow.badge(p).text, WhatsAppPhoneRow.accountWords(p), WhatsAppPhoneRow.keyWords(p)]
    }
    #expect(list["whatsapp"]?.phones?.count == 3)
    // A phone without its own key says the main phone's is tried, as Android does; orange only when there is none.
    let shared = WhatsAppPhone(number: "447700900789", keySet: true), none = WhatsAppPhone(number: "447700900789")
    #expect(WhatsAppPhoneRow.keyWords(shared) == "Not set · the main phone's key is tried" && WhatsAppPhoneRow.keyWords(none) == WhatsAppPhoneRow.keyWords(shared))
    #expect(WhatsAppPhoneRow.keyTone(shared) == .off && WhatsAppPhoneRow.keyTone(none) == .warn)
    #expect(WhatsAppPhoneRow.keyWords(WhatsAppPhone(number: "447700900456", keySet: true, ownKey: true)) == "Its own")
    _ = await m.start("whatsapp", WhatsAppPhone.signInBody(number: "447700900789"))
    shown += m.errors.values
    await m.setModule("whatsapp", on: true)
    await m.setModule("meetings", on: true)
    _ = await m.start("whatsapp", ["email": "alex@example.com", "numbers": "447700900123"])
    shown += m.errors.values
    #expect(m.errors["whatsapp"] != nil, "a refusal was read")
    // Settings ▸ Secrets, as a full server and as a set-up one: every key's row, Set sheet and Clear question, and the apply.
    for only in [false, true] {
      await demo.demoSecretsOnlyKeys(only)
      let o = try await demo.secretsOverview()
      #expect(!o.secrets.isEmpty)
      for s in o.secrets {
        shown += [s.name, s.shownDescription, s.hint, SecretKeyRow.meta(s), String(localized: "Clear \(s.name)?")]
      }
      if let a = o.apply { shown.append(SecretsStatusBar.applyLine(a, o)) }
    }
    await demo.demoSecretsOnlyKeys(false)
    let leaks = Self.leaks(shown)
    #expect(leaks.isEmpty, "Variable names shown:\n\(leaks.joined(separator: "\n"))")
  }

  /// The words written in the views' files: a literal in a Text, Button, Label, title, message or localized string.
  @Test func theViewsWriteNoVariableNames() throws {
    let files = try SelectionSummaryGuardTests.swiftFiles().filter { f in
      ["Connections", "Secrets"].contains { f.lastPathComponent.hasPrefix($0) }
    }
    #expect(files.count >= 4)
    let re = try NSRegularExpression(pattern: #"(?:Text|Button|Label|String\(localized:|title:|message:|text:|help\()\s*\(?\s*"((?:[^"\\]|\\.)*)""#)
    var found: [String] = []
    for f in files {
      for (i, line) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated() {
        let code = line.components(separatedBy: "//").first ?? line
        for match in re.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
          guard let r = Range(match.range(at: 1), in: code) else { continue }
          if KeyNames.hasVariable(String(code[r])) { found.append("\(f.lastPathComponent):\(i + 1): \(code[r])") }
        }
      }
    }
    #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
    // Nor is a key's variable put in text: `Text(secret.key)`, `title: s.key`, `"…\(k.key)…"`, a Touch ID reason's
    // `"set \(key)"` (calls and navigation take `.key`; what is shown takes `.name` or `.label`).
    let shownKey = try NSRegularExpression(pattern: #"(?:Text\(|title:\s*|SecretsBadge\(text:\s*|\\\()\s*(?:[A-Za-z_][A-Za-z0-9_.]*\.)?key\b(?![s:])"#)
    var keys: [String] = []
    for f in files {
      for (i, line) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated() {
        let code = line.components(separatedBy: "//").first ?? line
        if shownKey.firstMatch(in: code, range: NSRange(code.startIndex..., in: code)) != nil { keys.append("\(f.lastPathComponent):\(i + 1): \(code)") }
      }
    }
    #expect(keys.isEmpty, "A variable name shown:\n\(keys.joined(separator: "\n"))")
  }

  /// The guard can fail: a variable name in what is shown is found.
  @Test func theGuardSeesALeak() {
    #expect(Self.leaks(["Set WHATSAPP_DECRYPTION_KEY…", "Set the WhatsApp backup key…"]) == ["Set WHATSAPP_DECRYPTION_KEY…"])
    #expect(!KeyNames.hasVariable("Telegram api_id") && !KeyNames.hasVariable("OpenAI API key"))
  }
}
