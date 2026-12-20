import Foundation
import SwiftUI
import Testing
import UIKit
import SuslikKit
@testable import SuslikUI
@testable import Suslik

/// Nothing on the Asks and Circles screens is wider than the phone: laid out in a window on the smallest and the
/// largest iPhone, in English, in Russian and in a long pseudo-language, every measured piece (titles, rows, the
/// digest, each card's name) starts and ends inside the screen. A row of buttons that does not fit wraps; it never
/// widens the page (a Russian Asks page ran off both edges on an SE, "Сводка" read "одка", 14 Dec 2026).
@MainActor @Suite(.serialized) struct CirclesLayoutPhoneTests {
  private static func store(_ lang: String) -> Store {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0, circlesLang: lang),
           persist: false)
    return m.store!
  }

  @Test(arguments: ["en", "ru", "en-XA"])   // en-XA: the demo's long pseudo-language (DemoCircles.pseudoLang)
  func nothingOnTheCirclesScreensIsWiderThanThePhone(lang: String) async throws {
    let store = Self.store(lang)
    let m = store.circles
    await m.loadState()
    await m.loadAsks()
    await m.loadCircles()
    await m.loadAskers()
    await m.loadSettings()
    #expect(!m.openCards.isEmpty && m.digest != nil, "\(lang): the demo's cards and digest are there to lay out")
    let circle = try #require(m.ledger.circleIDs.first)
    let screens: [(String, AnyView)] = [
      ("asks", AnyView(AsksScreen(store: store))),
      ("circles", AnyView(CirclesScreen(store: store, route: .home))),
      ("circle", AnyView(CirclesScreen(store: store, route: .circle(circle)))),
      ("person", AnyView(CirclesScreen(store: store, route: .person("pe_DANAAAAA")))),
    ]
    for (size, frame) in LiveRoomPhoneTests.sizes {
      for (screen, view) in screens {
        let probe = ContrastProbe()
        let window = UIWindow(frame: CGRect(origin: .zero, size: frame))
        window.rootViewController = UIHostingController(rootView: NavigationStack { view }.environment(\.contrastProbe, probe))
        window.makeKeyAndVisible()
        await LiveRoomPhoneTests.settle(window, 1.2)
        let frames = probe.frames.filter { $0.value.width > 0 }
        #expect(frames.count >= 2, "\(lang) \(size) \(screen): measured \(frames.keys.sorted())")
        let out = frames.filter { $0.value.minX < -0.5 || $0.value.maxX > frame.width + 0.5 }
          .map { "\($0.key) x \(Int($0.value.minX))...\(Int($0.value.maxX))" }.sorted()
        #expect(out.isEmpty, "\(lang) \(size) \(screen): past the screen's edge (0...\(Int(frame.width))): \(out)")
        // every card's head as design 07 has it: when the question came, or "You declined", under "Dana Whitfield ·
        // Close friends" and at its left edge, never beside it squeezing the name into two lines
        if screen == "asks" {
          let heads = frames.keys.filter { $0.hasSuffix(" head") }.sorted()
          #expect(heads.count >= 2, "\(lang) \(size): card heads measured: \(heads)")
          for h in heads {
            let ask = h.dropLast(" head".count)
            guard let head = frames[h], let under = frames["\(ask) ago"] ?? frames["\(ask) declined"] else {
              Issue.record("\(lang) \(size) \(h): nothing measured under it"); continue
            }
            #expect(under.minY >= head.maxY - 0.5 && abs(under.minX - head.minX) < 0.5, "\(lang) \(size) \(h): \(head) over \(under)")
          }
        }
        // and what nothing probes, as it is drawn: the page's margins hold only its background. (The scroll view's
        // contentSize cannot tell: SwiftUI keeps it at the screen's width and centres wider content, cut on both
        // sides.) On the SE only, the simulator these tests run on, where the window is the screen and drawn whole.
        if size == "SE" {
          let drawn = Self.drawnInTheMargins(window, below: 100)
          #expect(drawn.isEmpty, "\(lang) \(size) \(screen): drawn in the margin at \(drawn.prefix(6))")
        }
        window.isHidden = true
      }
    }
  }

  /// The app's own sheets with a closing button and an action: [title, closing button, action]. The names in them are
  /// the demo's longest. The app's words are English only; the circles and contours sheets say the server's words.
  private static let sheets: [[String]] = [
    ["Connect Google Calendar", "Cancel", "Connect"], ["Connect the Telegram Bot", "Cancel", "Connect"], ["Connect the Telegram Bot", "Cancel", "Try Again"],
    ["Set Up This iPhone", "Cancel", "Set Up"], ["Set Up This Mac", "Cancel", "Set Up"], ["Add Your Own MCP Server", "Cancel", "Add"],
    ["Your Cap", "Cancel", "Save"], ["Backup key", "Cancel", "Try Again"], ["Backup key", "Cancel", "Set Up"], ["Backup key", "Cancel", "I've saved it"],
    ["Backup key", "Cancel", "Confirm"], ["Approve the Google Calendar Connector?", "Cancel", "Approve"], ["Approve the Update to Google Calendar?", "Cancel", "Approve"],
    ["Approve Add-on", "Cancel", "Approve"], ["Import My History", "Cancel", "Continue"], ["Sign In to Telegram", "Cancel", "Sign In"],
    ["Sign In to Telegram", "Cancel", "Start Again"], ["Your WhatsApp Backup Key", "Cancel", "Continue"], ["Your WhatsApp Backup's Google Account", "Cancel", "Continue"],
    ["Sign In to Google", "Cancel", "Sign In Again"], ["Connect Google", "Close", "Continue"], ["Create Your Google App", "Close", "Next"],
    ["Create Your Google App", "Close", "Save"], ["Create a Project", "Close", "Done"], ["Set Up Google's Sign-In Screen", "Close", "Done"],
    ["Publish the App", "Close", "Done"], ["Create the Client", "Close", "Next"], ["Turn On Gmail, Calendar and Contacts", "Close", "Done"],
    ["Link Your Account", "Close", "Link Account"], ["Link Your Account", "Close", "Next"], ["Check It Works", "Close", "Finish"],
    ["Archive 12 chats?", "Not Now", "Archive 12"], ["Add a Slack Workspace", "Cancel", "Save"], ["Card and Limits", "Cancel", "Save"],
    ["OpenRouter API key", "Cancel", "Save"],
  ]
  /// Circles' sheets: the server's words for [title, closing button, action].
  private static let circles: [[String]] = [
    ["sendPartsICan", "cancel", "send"], ["politeNo", "cancel", "send"], ["held", "cancel", "confirmHeld"], ["edit", "cancel", "review"], ["edit", "cancel", "send"],
    ["addSentence", "cancel", "review"], ["addSentence", "cancel", "send"], ["newCircle", "cancel", "save"], ["inviteNew", "cancel", "invite"],
    ["title.state", "cancel", "confirm"], ["title.state", "cancel", "done"], ["title.state", "later", "save"], ["addDevice", "cancel", "confirm"], ["recover", "cancel", "confirm"],
    ["newRecoveryCode", "cancel", "confirm"], ["newRecoveryCode", "cancel", "done"], ["trips", "cancel", "save"], ["homeTimeZone", "cancel", "save"], ["displayName", "cancel", "save"],
  ]

  /// A sheet's action is in the top bar only where the title has room for all its words beside it: else it is at the
  /// bottom. In Russian "Send the parts I can answer" was cut, and "Held" was broken in two or not there. The list is
  /// what moves, so that a new sheet, or a word that grew, is looked at.
  @Test func theSheetsWhoseButtonIsAtTheBottom() async throws {
    var moved: Set<String> = []
    func look(_ lang: String, _ t: String, _ close: String, _ action: String) {
      // half-height sheets are 17 pt narrower than the screen
      for (size, width) in [("SE", 358.0), ("Pro Max", 423)] where !SheetBar.fits(t, between: close, and: action, width: width, at: .large) {
        moved.insert("\(lang) \(size): \(t) / \(close) / \(action)")
      }
    }
    for s in Self.sheets { look("en", s[0], s[1], s[2]) }
    for lang in ["en", "ru"] {
      let store = Self.store(lang), m = store.circles, c = store.contours
      await m.loadState()
      await m.loadAsks()
      await m.loadCircles()
      await m.loadSettings()
      await c.load()
      for s in Self.circles {
        #expect(s.allSatisfy { !m.word($0).isEmpty }, "a word is missing: \(s)")
        look(lang, m.word(s[0]), m.word(s[1]), m.word(s[2]))
      }
      let w = c.words
      for (t, a) in [("rename", "save"), ("split", "split"), ("addContour", "save")] { look(lang, w[t], w["cancel"], w[a]) }
      for n in (c.page?.contours ?? []).map(\.name) { for a in ["save", "merge"] { look(lang, n, w["cancel"], w[a]) } }
    }
    print("SHEETS " + moved.sorted().joined(separator: "\nSHEETS "))
    #expect(moved.filter { $0.hasPrefix("ru") && $0.contains(" SE") }.count >= 2 && !moved.contains { $0.hasPrefix("en Pro Max: ") && $0.contains("Send") }, "\(moved.sorted())")
  }

  /// He reads everything a sheet says before he sends: opened at half height it shows all of it above its button, or it
  /// opens at its whole height (the answer was cut, and what is left out of it was below the edge). On the SE, presented
  /// as the app presents them.
  @Test func aSheetHidesNothingHeHasToRead() async throws {
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    for lang in ["en", "ru"] {
      let store = Self.store(lang), m = store.circles
      await m.loadState()
      await m.loadAskers()
      await m.loadAsks()
      let parts = try #require(m.openCards.lazy.compactMap { c in m.proposal(c, .partial).map { (c, $0) } }.first)
      let no = try #require(m.openCards.lazy.compactMap { c in m.proposal(c, .refusal).map { (c, $0) } }.first)
      let own = try #require(m.openCards.first { $0.ready })
      let sheets: [(String, () -> AnyView)] = [
        ("the parts he can answer", { AnyView(ProposalSheet(model: m, card: parts.0, proposal: parts.1) {}) }),
        ("a polite no", { AnyView(ProposalSheet(model: m, card: no.0, proposal: no.1) {}) }),
        ("his own words, a link refused", {
          CirclesCapture.sheet = .refused
          return AnyView(EditAnswerSheet(model: m, card: own, sentence: false) {})
        }),
        ("held", {
          CirclesCapture.heldText = "Sorry, I'm at the clinic with Marco Rossi that morning."
          return AnyView(EditAnswerSheet(model: m, card: own, sentence: false) {})
        }),
      ]
      for (name, sheet) in sheets {
        defer { (CirclesCapture.sheet, CirclesCapture.heldText) = (nil, nil) }
        let window = UIWindow(windowScene: scene)
        let view = sheet()
        window.rootViewController = UIHostingController(rootView: Color.clear.sheet(isPresented: .constant(true)) { view })
        window.makeKeyAndVisible()
        await LiveRoomPhoneTests.settle(window, 5)   // the demo holds an answer two looks after it was checked
        let shown = try #require(window.rootViewController?.presentedViewController?.viewIfLoaded, "\(lang) \(name): no sheet")
        let page = try #require(LiveRoomPhoneTests.views(UIScrollView.self, in: shown).first { !($0 is UITextView) }, "\(lang) \(name): no page")
        let whole = shown.convert(shown.bounds, to: nil).minY < window.bounds.height * 0.2
        let hidden = page.contentSize.height + page.adjustedContentInset.top + page.adjustedContentInset.bottom - page.bounds.height
        print("SHEET \(lang) \(name): \(whole ? "whole" : "half"), \(Int(hidden)) pt more than fit")
        if name == "a polite no" { #expect(!whole, "\(lang): it fits at half height, so it stays there") }
        #expect(whole || hidden <= 1, "\(lang) \(name): \(Int(hidden)) pt of it are out of sight at half height")
        window.rootViewController?.dismiss(animated: false)
        window.isHidden = true
        await LiveRoomPhoneTests.settle(window, 0.3)
      }
    }
  }

  /// Points ("x,y") below [top] (and above the bottom 60) where something other than the page's background is drawn in
  /// its margins: the first 8 pt on the left, and 7 to 14 pt from the right (clear of the scroll indicator). Every page
  /// here pads by 16.
  static func drawnInTheMargins(_ window: UIWindow, below top: Int) -> [String] {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.preferredRange = .standard
    let image = UIGraphicsImageRenderer(size: window.bounds.size, format: format).image { c in
      if !window.drawHierarchy(in: window.bounds, afterScreenUpdates: true) { window.layer.render(in: c.cgContext) }
    }
    guard let cg = image.cgImage, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return ["no picture"] }
    let (w, h) = (cg.width, cg.height)
    var px = [UInt8](repeating: 0, count: w * h * 4)
    let drew = px.withUnsafeMutableBytes { buf -> Bool in
      guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
      ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
      return true
    }
    guard drew else { return ["no context"] }
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    UIColor.systemGroupedBackground.resolvedColor(with: window.traitCollection).getRed(&r, green: &g, blue: &b, alpha: &a)
    let bg = [Int(r * 255), Int(g * 255), Int(b * 255)]
    var out: [String] = []
    for y in stride(from: top, to: h - 60, by: 2) {   // above the bottom's scroll-edge blur
      for x in Array(0..<8) + Array((w - 14)..<(w - 7)) {
        let i = (y * w + x) * 4
        if abs(Int(px[i]) - bg[0]) + abs(Int(px[i + 1]) - bg[1]) + abs(Int(px[i + 2]) - bg[2]) > 48 { out.append("\(x),\(y)"); break }
      }
    }
    return out
  }
}
