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
