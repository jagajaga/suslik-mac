import AppKit
import Foundation
import SwiftUI
import Testing
import SuslikUI
@testable import Suslik

/// A section list row's line ("6 waiting for you · 2 need your own answer · 1 to review"), as drawn: it breaks only
/// between parts, each part whole on one line, and a "·" stands only between two parts on the same line, never at a
/// line's end or start (the Russian Asks row ended "Заде…" at 1180, then a line ended "Нужен ваш ответ: 1 ·", 15 Dec
/// 2026).
@MainActor @Suite(.serialized) struct SectionListRowTests {
  static let parts = ["6 вопросов ждут вас", "Нужен ваш ответ: 2", "Проверить: 1", "Задержано: 2"]

  /// The list column's text widths (the Asks row's is about 213 pt) and down to one part a line.
  @Test(arguments: [120.0, 160.0, 220.0, 300.0])
  func aRowLineBreaksOnlyBetweenItsParts(width: Double) async throws {
    let probe = ContrastProbe()
    let view = PartsLine(parts: Self.parts, probe: "line").font(.caption)
    let window = Self.host(view, width: width, probe: probe)
    defer { window.close() }
    await Self.until { (0..<Self.parts.count).allSatisfy { probe.frames["line part \($0)"] != nil } }
    let at = "at \(Int(width))"
    let part = try (0..<Self.parts.count).map { try #require(probe.frames["line part \($0)"], "\(at): part \($0) not laid out") }
    var breaks = 0
    for (i, p) in part.enumerated() {
      // whole, inside the line's width
      #expect(p.minX >= -0.5 && p.maxX <= width + 0.5, "\(at): part \(i) at \(p)")
      guard i > 0 else { continue }
      let prev = part[i - 1], dot = probe.frames["line dot \(i)"]
      let shown = dot.map { $0.width > 0 && $0.height > 0 } ?? false
      if abs(p.minY - prev.minY) < 0.5 {
        // on the line of the part before it: a "·" between the two
        #expect(shown, "\(at): no \"·\" between parts \(i - 1) and \(i) on one line")
        if let d = dot, shown {
          #expect(d.minX >= prev.maxX - 0.5 && d.maxX <= p.minX + 0.5 && d.midY > prev.minY && d.midY < prev.maxY,
                  "\(at): the \"·\" before part \(i) at \(d), between \(prev) and \(p)")
        }
      } else {
        // a new line: under the one before, from its start, and no "·" at the break (at either line's end)
        breaks += 1
        #expect(p.minY >= prev.maxY - 0.5 && abs(p.minX) < 0.5, "\(at): part \(i) at \(p) after \(prev)")
        #expect(!shown, "\(at): a \"·\" drawn at the break before part \(i): \(dot.map { "\($0)" } ?? "")")
      }
    }
    if width <= 220 { #expect(breaks > 0, "\(at): the line should break") }
  }

  static func host(_ view: some View, width: Double, probe: ContrastProbe) -> NSWindow {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.borderless], backing: .buffered,
                          defer: false)
    window.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view.frame(width: width, alignment: .topLeading).frame(maxHeight: .infinity, alignment: .top)
      .environment(\.layoutProbe, probe))
    window.contentView = host
    window.orderFrontRegardless()
    host.layoutSubtreeIfNeeded()
    return window
  }

  static func until(_ ok: () -> Bool) async {
    let end = ContinuousClock.now.advanced(by: .seconds(5))
    while !ok(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(50)) }
    try? await Task.sleep(for: .milliseconds(200))
  }
}
