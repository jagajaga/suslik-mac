import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// Settings ▸ Connections drawn offscreen against the demo server: the page at the settings window's width and a wider
/// one, each sheet, light and dark (`SUSLIK_SNAPSHOTS=DIR swift test --filter ConnectionsSnapshotTests`). Without the
/// variable it still draws them and checks that their words are drawn at all. feature: connect.list
@MainActor @Suite struct ConnectionsSnapshotTests {
  static func model() async -> (ConnectionsModel, DemoBackend) {
    let demo = DemoBackend(wordDelay: 0)
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    return (m, demo)
  }

  @Test func pagesDrawTheirWords() async throws {
    let (m, _) = await Self.model()
    #expect(m.list?.connections.count == 6)
    let rep = try #require(await Offscreen.draw(ConnectionsSettings(model: m), size: NSSize(width: 640, height: 900), settle: 0.8))
    // The first section's header and rows, and further down the switches.
    #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 20, width: 580, height: 200)) > 0.01, "the accounts")
    #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 500, width: 580, height: 300)) > 0.01, "the switches")
    let sheets: [(String, AnyView)] = [
      ("google", AnyView(GoogleSetupSheet(connections: m) { _ in })),
      ("whatsapp", AnyView(HistoryImportSheet(model: m, only: .whatsapp, polls: false, close: {}))),
      ("telegram", AnyView(HistoryImportSheet(model: m, only: .telegram, polls: false, close: {}))),
      ("history", AnyView(HistoryImportSheet(model: m, polls: false, close: {}))),
      ("bot", AnyView(BotConnectSheet(model: m, close: {}))),
    ]
    for (name, v) in sheets {
      let r = try #require(await Offscreen.draw(v.frame(maxHeight: .infinity, alignment: .top), size: NSSize(width: 460, height: 420), settle: 0.5))
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 16, width: 300, height: 24)) > 0.02, "\(name): its title")
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 50, width: 420, height: 120)) > 0.01, "\(name): its words")
    }
  }

  /// Import My History (feature: connect.list): each step of both flows draws its words; the Telegram step draws the
  /// QR code (no phone number form); a failed sign-in draws its reason in the failure colour; the import's state shows
  /// on the Connections page's first row.
  @Test func historyImportDrawsEachStep() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = ConnectionsModel(backend: demo, fast: 0.05, slow: 60)
    await m.load()
    func red(_ rep: NSBitmapImageRep) -> Int {
      var n = 0
      for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
          guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
          if c.redComponent > 0.55 && c.greenComponent < 0.35 && c.blueComponent < 0.35 { n += 1 }
        }
      }
      return n
    }
    func draw(_ f: HistoryImportFlow, height: CGFloat = 520) async throws -> NSBitmapImageRep {
      try #require(await Offscreen.draw(HistoryImportSheet(flow: f).frame(maxHeight: .infinity, alignment: .top), size: NSSize(width: 480, height: height), settle: 0.4))
    }
    func flow(_ m: ConnectionsModel) -> HistoryImportFlow {
      HistoryImportFlow(connections: m, secrets: SecretsModel(backend: m.backend, signer: PictureSigner()), demoSetUpCode: DemoSecrets.code)
    }
    let f = flow(m)
    await f.load()
    let choose = try await draw(f)
    #expect(Offscreen.ink(choose, in: CGRect(x: 20, y: 50, width: 440, height: 220)) > 0.01, "the choice")
    f.toggle(.telegram); f.next()
    // Once its sign-in started: the code stays (the demo's phone does not scan it).
    await until("Telegram's sign-in started") { m.logins["telegram"] != nil }
    // Held at the QR code, and followed from there: the sign-in followed since it started moves on by itself (its code
    // shows, then is scanned a few looks later, done), and on a busy Mac it was done, and no longer followed, before
    // this line: the QR code never came (run 49068060482).
    await demo.showConnectLogin("telegram", "qr")
    m.follow("telegram")
    await until("the QR code") { m.login("telegram")?.state == .qr }
    let qr = try await draw(f)
    if let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] { try Offscreen.write(qr, "\(dir)/history-qr.png") }
    // The code's quiet zone and modules: a white square with dark modules in the middle of the sheet.
    #expect(Offscreen.ink(qr, in: CGRect(x: 160, y: 140, width: 160, height: 160)) > 0.15, "the QR code")
    #expect(red(qr) == 0, "no failure drawn while the code is shown")
    await demo.showConnectLogin("telegram", "failed")
    m.follow("telegram")
    await until("the sign-in failed") { m.login("telegram")?.state == .failed }
    #expect(red(try await draw(f)) > 40, "Telegram's reason, in the failure colour")
    f.close()
    // WhatsApp's key, a short paste, the account.
    let w = flow(m)
    await w.load()
    w.toggle(.whatsapp); w.next()
    #expect(w.step == .whatsappKey)
    let key = try await draw(w)
    #expect(Offscreen.ink(key, in: CGRect(x: 20, y: 50, width: 440, height: 220)) > 0.01, "the key's steps")
    await w.pasteKey("1234 5678")
    #expect(red(try await draw(w)) > 40, "a short paste says why, in the failure colour")
    await w.pasteKey(String(repeating: "1234 5678\n", count: 8))
    #expect(w.step == .whatsappAccount)
    let account = try await draw(w, height: 360)
    #expect(Offscreen.ink(account, in: CGRect(x: 20, y: 50, width: 440, height: 200)) > 0.01, "the account form")
    // The page: its first row says what each source's history is doing.
    await demo.showConnectHistory("telegram", "importing")
    await m.load()
    let page = try #require(await Offscreen.draw(ConnectionsSettings(model: m), size: NSSize(width: 640, height: 900), settle: 0.8))
    #expect(Offscreen.ink(page, in: CGRect(x: 30, y: 20, width: 580, height: 140)) > 0.01, "Your Chat History")
  }

  /// The server's sentence is shown unless it repeats the badge (in English too: the server's words are English) or
  /// only names the keys the Set buttons under it name.
  @Test func theDetailIsShownWhenItSaysMore() {
    func c(_ state: Connection.State, _ detail: String, needs: [String] = [], kind: Connection.Kind = .signin) -> Connection {
      Connection(id: kind == .toggle ? "meetings" : "whatsapp", title: "T", kind: kind, state: state, detail: detail, needs: needs,
                 module: kind == .toggle ? .init(name: "m", on: false) : nil)
    }
    #expect(!ConnectionRow.showsDetail(c(.off, "Off.", kind: .toggle)))
    #expect(!ConnectionRow.showsDetail(c(.needsKeys, "Needs WHATSAPP_DECRYPTION_KEY", needs: ["WHATSAPP_DECRYPTION_KEY"])))
    #expect(ConnectionRow.showsDetail(c(.needsKeys, "Needs your Google OAuth client", needs: ["GOOGLE_OAUTH_CLIENT_ID"])))
    #expect(ConnectionRow.showsDetail(c(.connected, "Connected: ann@gmail.com")))
    #expect(!ConnectionRow.showsDetail(c(.connected, "")))
  }

  /// The Telegram code is drawn pixel-exact: black modules on white, 4 white modules round it, every module the same
  /// whole number of pixels, and a camera reads it back.
  @Test func theTelegramCodeIsCrisp() throws {
    let qr = try #require(ConnectQR(rows: DemoConnections.qrRows))
    for scale in [1, 2, 3] as [CGFloat] {
      let (cg, total) = try #require(PairQR.pixels(matrix: qr.modules, points: 230, scale: scale))
      #expect(total == qr.size + 8)
      #expect(cg.width == cg.height && cg.width % total == 0 && CGFloat(cg.width) >= 230 * scale)
      let k = cg.width / total
      let rep = NSBitmapImageRep(cgImage: cg)
      func dark(_ x: Int, _ y: Int) -> Bool { (rep.colorAt(x: x, y: y)?.brightnessComponent ?? 1) < 0.5 }
      for r in 0..<total {
        for c in 0..<total {
          let inside = (4..<(qr.size + 4)).contains(r) && (4..<(qr.size + 4)).contains(c)
          let want = inside && qr.modules[r - 4][c - 4]
          // The module's middle and its corners: one colour throughout.
          for (dx, dy) in [(k / 2, k / 2), (0, 0), (k - 1, k - 1)] {
            #expect(dark(c * k + dx, r * k + dy) == want, "module \(r),\(c) at \(scale)x")
          }
        }
      }
    }
    let image = PairQR.image(matrix: qr.modules, points: 230)
    #expect(qrMessages(image).first?.hasPrefix("tg://login?token=") == true)
  }

  /// A server set up from the setup page publishes API keys only: Secrets shows that page alone, the Google client's
  /// keys on it, and no page picker.
  @Test func secretsOnASetUpServerShowAPIKeysOnly() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoSecretsOnlyKeys(true)
    let m = SecretsModel(backend: demo, signer: PictureSigner())
    await m.load()
    #expect(SecretsPage.shown(m.overview) == [.keys])
    let rep = try #require(await Offscreen.draw(SecretsSettings(model: m, page: .google), size: NSSize(width: 640, height: 640), settle: 0.8))
    #expect(Offscreen.ink(rep, in: CGRect(x: 160, y: 12, width: 320, height: 26)) < 0.005, "no page picker")
    #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 30, width: 580, height: 200)) > 0.01, "the API keys, not the Google page")
    await demo.demoSecretsOnlyKeys(false)
    await m.load()
    #expect(SecretsPage.shown(m.overview) == SecretsPage.allCases, "a full server: every page")
  }

  /// A key a connection needs opens on Secrets ▸ API Keys with its Set sheet.
  @Test func aNeededKeyOpensItsSheet() async throws {
    #expect(SettingsTab(page: "connections") == .connections)
    #expect(SettingsTab(page: "ext-google-drive") == .connections, "the assistant's link to a service's page")
    #expect(SettingsTab(page: "secrets-key-OPENAI_API_KEY") == .secure, "the assistant's link to a key it needs")
    #expect(SettingsTab(page: "connections-telegram") == .connections && SettingsTab(page: "connector-oura") == .connections)
    SettingsRouter.shared.openSecret("WHATSAPP_DECRYPTION_KEY")
    #expect(SettingsRouter.shared.tab == .secure && SettingsRouter.shared.secretKey == "WHATSAPP_DECRYPTION_KEY")
    let model = await SecretsSnapshotTests.demoModel(enrolled: true)
    _ = await Offscreen.draw(SecretsSettings(model: model, page: .payments), size: NSSize(width: 640, height: 640), settle: 0.5)
    #expect(SettingsRouter.shared.secretKey == nil, "taken by the Secrets page")
    SettingsRouter.shared.tab = .account
  }

  @Test func pictures() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      let (m, demo) = await Self.model()
      for width in [640, 960] as [CGFloat] {
        try Offscreen.write(await Offscreen.draw(ConnectionsSettings(model: m), size: NSSize(width: width, height: 900), look: look, settle: 0.8),
                            "\(dir)/connections-\(Int(width))-\(name).png")
      }
      let views: [(String, AnyView)] = [
        ("google", AnyView(GoogleSetupSheet(connections: m) { _ in })),
        ("history", AnyView(HistoryImportSheet(model: m, polls: false, close: {}))),
        ("whatsapp", AnyView(HistoryImportSheet(model: m, only: .whatsapp, polls: false, close: {}))),
        ("telegram", AnyView(HistoryImportSheet(model: m, only: .telegram, polls: false, close: {}))),
        ("bot", AnyView(BotConnectSheet(model: m, close: {}))),
      ]
      for (n, v) in views {
        try Offscreen.write(await Offscreen.draw(v.frame(maxHeight: .infinity, alignment: .top), size: NSSize(width: 460, height: 460), look: look, settle: 0.6),
                            "\(dir)/connect-\(n)-\(name).png")
      }
      await demo.showConnectLogin("telegram", "password")
      await m.load()
      try Offscreen.write(await Offscreen.draw(HistoryImportSheet(model: m, only: .telegram, polls: false, close: {}).frame(maxHeight: .infinity, alignment: .top),
                                               size: NSSize(width: 440, height: 300), look: look, settle: 0.6),
                          "\(dir)/connect-telegram-password-\(name).png")
    }
  }
}
