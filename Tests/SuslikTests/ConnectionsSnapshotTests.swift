import AppKit
import SwiftUI
import Testing
@testable import Suslik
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
      ("google", AnyView(GoogleConnectSheet(model: m, close: {}))),
      ("whatsapp", AnyView(WhatsAppConnectSheet(model: m, close: {}))),
      ("telegram", AnyView(TelegramConnectSheet(model: m, close: {}))),
      ("bot", AnyView(BotConnectSheet(model: m, close: {}))),
    ]
    for (name, v) in sheets {
      let r = try #require(await Offscreen.draw(v.frame(maxHeight: .infinity, alignment: .top), size: NSSize(width: 460, height: 420), settle: 0.5))
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 16, width: 300, height: 24)) > 0.02, "\(name): its title")
      #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 50, width: 420, height: 120)) > 0.01, "\(name): its words")
    }
  }

  /// Telegram by phone number (feature: connect.telegram): the number form, the code, and a failure, whose reason is
  /// drawn in the failure colour with Start Again.
  @Test func telegramByPhoneDrawsEachStep() async throws {
    let (m, demo) = await Self.model()
    func red(_ rep: NSBitmapImageRep) -> Int {
      var n = 0
      for y in stride(from: 0, to: rep.pixelsHigh, by: 1) {
        for x in stride(from: 0, to: rep.pixelsWide, by: 1) {
          guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
          if c.redComponent > 0.55 && c.greenComponent < 0.35 && c.blueComponent < 0.35 { n += 1 }
        }
      }
      return n
    }
    let size = NSSize(width: 440, height: 420)
    await demo.showConnectLogin("telegram", "none")
    let phone = try #require(await Offscreen.draw(TelegramConnectSheet(model: m, close: {}, phone: true).frame(maxHeight: .infinity, alignment: .top), size: size))
    #expect(Offscreen.ink(phone, in: CGRect(x: 20, y: 50, width: 400, height: 120)) > 0.01, "the number form")
    await demo.showConnectLogin("telegram", "code")
    await m.load()
    #expect(m.login("telegram")?.state == .code)
    let code = try #require(await Offscreen.draw(TelegramConnectSheet(model: m, close: {}).frame(maxHeight: .infinity, alignment: .top), size: size))
    #expect(Offscreen.ink(code, in: CGRect(x: 20, y: 50, width: 400, height: 120)) > 0.01, "the code step")
    #expect(red(code) == 0, "no failure drawn while the code is asked for")
    await demo.showConnectLogin("telegram", "failed")
    await m.load()
    #expect(m.login("telegram")?.state == .failed)
    let failed = try #require(await Offscreen.draw(TelegramConnectSheet(model: m, close: {}, byPhone: true).frame(maxHeight: .infinity, alignment: .top), size: size))
    #expect(red(failed) > 40, "Telegram's reason, in the failure colour")
    // The failure stays on the screen: the sheet did not start a new sign-in over it.
    #expect(m.login("telegram")?.state == .failed)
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
        ("google", AnyView(GoogleConnectSheet(model: m, close: {}))),
        ("whatsapp", AnyView(WhatsAppConnectSheet(model: m, close: {}))),
        ("telegram-qr", AnyView(TelegramConnectSheet(model: m, close: {}))),
        ("bot", AnyView(BotConnectSheet(model: m, close: {}))),
      ]
      for (n, v) in views {
        try Offscreen.write(await Offscreen.draw(v.frame(maxHeight: .infinity, alignment: .top), size: NSSize(width: 460, height: 460), look: look, settle: 0.6),
                            "\(dir)/connect-\(n)-\(name).png")
      }
      await demo.showConnectLogin("telegram", "password")
      await m.load()
      try Offscreen.write(await Offscreen.draw(TelegramConnectSheet(model: m, close: {}).frame(maxHeight: .infinity, alignment: .top),
                                               size: NSSize(width: 440, height: 300), look: look, settle: 0.6),
                          "\(dir)/connect-telegram-password-\(name).png")
    }
  }
}
