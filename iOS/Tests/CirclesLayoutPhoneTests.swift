import Foundation
import SwiftUI
import Testing
import UIKit
import SuslikKit
import SuslikUI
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
        // and what nothing probes: the page's scroll content itself is no wider than the screen
        let scrolls = LiveRoomPhoneTests.views(UIScrollView.self, in: window).filter { $0.bounds.width > frame.width / 2 }
        #expect(!scrolls.isEmpty, "\(lang) \(size) \(screen): no scroll view to measure")
        let wide = scrolls.filter { $0.contentSize.width > $0.bounds.width + 0.5 }.map { "\(Int($0.contentSize.width)) in \(Int($0.bounds.width))" }
        #expect(wide.isEmpty, "\(lang) \(size) \(screen): scroll content wider than the screen: \(wide)")
        window.isHidden = true
      }
    }
  }
}
