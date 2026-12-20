// feature: asks.list
import AppKit
import CirclesCore
import Foundation
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// The Questions tab as drawn (design 07; suslik-mac#115's review): everything written on it reads at WCAG's 4.5:1
/// against what is behind it, in the light look and the dark, at the Mac's two detail widths, in English and Russian,
/// for each of the demo's states (each writes other lines: the template's "Filled in from…" under a card with nothing
/// written, "Goes automatically…", a declined card).
///
/// Not only the words marked for measuring (`.contrastProbe`): every word drawn is found in the picture itself (Ink):
/// what stands out from the page's and the cards' backgrounds, in runs of rows, cut into words where a gap opens, each
/// measured on its own; the buttons (the system's own style, `.layoutProbe`) and the quote's bar beside their words
/// are left out. So a line nobody marked cannot slip under 4.5:1 again: "Suslik wrote this from your calendar" (the
/// green that read 2.25:1 on a light card), the amber "isn't confirmed" and the purple "Filled in from…" (under 2:1
/// and 3.4:1). `SUSLIK_SNAPSHOTS=DIR swift test --filter AsksLooksTests` writes the pictures.
@MainActor @Suite(.serialized) struct AsksLooksTests {
  /// The demo's states, each a page of its own: nil is the demo as it starts.
  static let states: [DemoCircles.Case?] = [nil, .drafting, .automatic, .declined]

  @Test(arguments: [("en", 391.0), ("ru", 391.0), ("en", 671.0), ("ru", 671.0)])
  func everyWordReads(lang: String, width: Double) async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for state in Self.states {
      let backend = DemoBackend(wordDelay: 0, circlesLang: lang)
      if let state { await backend.show(state) }
      let m = CirclesModel(backend: backend, device: ApproverDevice(service: "test", demo: true), local: LocalWords(lang: lang))
      await m.loadState()
      await m.loadAsks()
      await m.loadCircles()
      await m.loadAskers()
      await m.loadSettings()
      let shows = state?.rawValue ?? "start"
      #expect(!m.openCards.isEmpty, "\(lang) \(shows): the demo's cards")
      for (look, name) in MemorySourceLooksTests.looks {
        let at = "\(lang) \(Int(width)) \(shows) \(name)"
        let probe = ContrastProbe(), buttons = ContrastProbe()
        let page = AsksPlace(model: m).padding(24).environment(\.contrastProbe, probe).environment(\.layoutProbe, buttons)
        let rep = try await Self.draw(page, width: width, look: look)
        if let dir { try Offscreen.write(rep, "\(dir)/asks-\(lang)-\(Int(width))-\(shows)-\(name).png") }
        let picture = try #require(rep.cgImage)
        let k = CGFloat(rep.pixelsWide) / width
        func px(_ r: CGRect) -> CGRect { CGRect(x: r.minX * k, y: r.minY * k, width: r.width * k, height: r.height * k).integral }
        let words = Ink.words(picture, leavingOut: buttons.frames.values.map { px($0.insetBy(dx: -2, dy: -2)) }, scale: k)
        #expect(words.count >= 80, "\(at): words found in the picture: \(words.count)")
        var low: [String] = []
        let marked = probe.visibleFrames.compactMap { f in f.value.width > 2 && f.value.height > 2 ? (f.key, px(f.value)) : nil }
        let found = words.map { ("word at \(Int($0.minX / k)),\(Int($0.minY / k)) \(Int($0.width / k))x\(Int($0.height / k))", $0) }
        for (what, r) in marked + found {
          guard r.maxY <= CGFloat(rep.pixelsHigh), r.maxX <= CGFloat(rep.pixelsWide) else { continue }
          let ratio = TextContrast.ratio(picture, r) ?? 0
          if ratio < 4.5 { low.append(String(format: "%@ %.2f", what, ratio)) }
        }
        #expect(low.isEmpty, "\(at): below 4.5:1: \(low.sorted())")
        if state == nil {
          for w in ["suggestion label", "suggestion", "digest question", "seen entry"] { #expect(probe.frames[w] != nil, "\(at): \(w) drawn") }
        }
      }
    }
  }

  /// [view] at [width] in a borderless window as tall as it wants, drawn.
  static func draw(_ view: some View, width: CGFloat, look: NSAppearance.Name) async throws -> NSBitmapImageRep {
    _ = NSApplication.shared
    let root = view.frame(width: width, alignment: .topLeading).background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, look == .darkAqua ? .dark : .light)
    let host = NSHostingView(rootView: root)
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 5000), styleMask: [.borderless], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: look)
    defer { window.close() }
    window.contentView = host
    host.frame = NSRect(x: 0, y: 0, width: width, height: 5000)
    host.layoutSubtreeIfNeeded()
    try? await Task.sleep(for: .seconds(1))
    let height = min(5000, ceil(host.fittingSize.height))
    window.setContentSize(NSSize(width: width, height: height))
    host.frame = NSRect(x: 0, y: 0, width: width, height: height)
    host.layoutSubtreeIfNeeded()
    try? await Task.sleep(for: .milliseconds(500))
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    host.cacheDisplay(in: host.bounds, to: rep)
    return rep
  }

  /// The words of a drawn page found in its pixels (no layout needed), for TextContrast to measure each.
  enum Ink {
    /// Linear light of an 8-bit sRGB channel.
    static let linear: [Double] = (0..<256).map { v in let c = Double(v) / 255; return c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }

    /// Each word's box (pixels, from the top left, a little room around it): a pixel is ink when it stands out by
    /// 1.5:1 from both of the page's two commonest colours (the window's and the cards'); rows with ink make a line, and
    /// a line is cut where [gap] points of columns have none. Ink inside [leavingOut] (the buttons) is not looked at; a
    /// box at most 4 pt wide and 16 pt tall is a quote's bar, not a word.
    static func words(_ image: CGImage, leavingOut: [CGRect], scale: CGFloat, gap: CGFloat = 3.5) -> [CGRect] {
      let w = image.width, h = image.height
      guard let space = image.colorSpace?.model == .rgb ? image.colorSpace : CGColorSpace(name: CGColorSpace.sRGB),
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return [] }
      ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
      guard let data = ctx.data else { return [] }
      let bytes = data.bindMemory(to: UInt8.self, capacity: w * h * 4)
      var lum = [Double](repeating: 0, count: w * h)
      var counts: [Int: Int] = [:]
      for i in 0..<(w * h) {
        let r = Int(bytes[i * 4]), g = Int(bytes[i * 4 + 1]), b = Int(bytes[i * 4 + 2])
        lum[i] = 0.2126 * linear[r] + 0.7152 * linear[g] + 0.0722 * linear[b]
        if i % 7 == 0 { counts[(r << 16) | (g << 8) | b, default: 0] += 1 }
      }
      let common = counts.sorted { $0.value > $1.value }.prefix(2).map { c -> Double in
        0.2126 * linear[c.key >> 16 & 0xFF] + 0.7152 * linear[c.key >> 8 & 0xFF] + 0.0722 * linear[c.key & 0xFF]
      }
      func ratio(_ a: Double, _ b: Double) -> Double { (max(a, b) + 0.05) / (min(a, b) + 0.05) }
      var ink = [Bool](repeating: false, count: w * h)
      for i in 0..<(w * h) { ink[i] = common.allSatisfy { ratio(lum[i], $0) >= 1.5 } }
      for r in leavingOut {
        let x0 = max(0, Int(r.minX)), x1 = min(w, Int(r.maxX)), y0 = max(0, Int(r.minY)), y1 = min(h, Int(r.maxY))
        guard x0 < x1, y0 < y1 else { continue }
        for y in y0..<y1 { for x in x0..<x1 { ink[y * w + x] = false } }
      }
      // lines: runs of rows with ink
      var rows: [Range<Int>] = []
      var start: Int?
      for y in 0...h {
        let has = y < h && (0..<w).contains { ink[y * w + $0] }
        if has, start == nil { start = y }
        if !has, let s = start { rows.append(s..<y); start = nil }
      }
      let cut = Int((gap * scale).rounded()), pad = 3
      var out: [CGRect] = []
      for band in rows {
        var cols = [Bool](repeating: false, count: w)
        for y in band { for x in 0..<w where ink[y * w + x] { cols[x] = true } }
        var x = 0
        while x < w {
          guard cols[x] else { x += 1; continue }
          var end = x, blank = 0, next = x
          while next < w, blank <= cut {
            if cols[next] { end = next; blank = 0 } else { blank += 1 }
            next += 1
          }
          let box = CGRect(x: x, y: band.lowerBound, width: end - x + 1, height: band.count)
          x = end + 1
          if box.width <= 4 * scale && box.height >= 16 * scale { continue }   // a quote's bar
          if box.width * box.height < 9 { continue }
          out.append(box.insetBy(dx: -CGFloat(pad), dy: -CGFloat(pad)).intersection(CGRect(x: 0, y: 0, width: w, height: h)))
        }
      }
      return out
    }
  }
}
