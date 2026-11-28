import AppKit
import SwiftUI
import Testing
@testable import Suslik

/// The chat's jump-to-end button hangs above the composer, clear of it: never on it (it covered the microphone on
/// macOS 26: Looks run 43946103820, 8-favourites).
@MainActor @Suite struct HangingAboveTests {
  @MainActor final class Frames { var bar = CGRect.zero; var button = CGRect.zero }

  @Test func theButtonIsAboveTheBarAtEveryWidth() async throws {
    for width in [380, 567, 900, 1400, 2057] as [CGFloat] {
      let frames = Frames()
      let view = VStack(spacing: 0) {
        Spacer(minLength: 0)
        // The bar: as wide as the column, 60 high, at the bottom (as the composer's inset is).
        Color.gray.frame(height: 60).frame(maxWidth: .infinity)
          .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.bar = $0 }
          .hangingAbove(trailing: 28, gap: 10) {
            Color.blue.frame(width: 34, height: 34)
              .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { frames.button = $0 }
          }
      }
      .frame(width: width, height: 400)
      let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400), styleMask: [.borderless], backing: .buffered, defer: false)
      let host = NSHostingView(rootView: view)
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      await until("the button and the bar laid out at width \(width)") { frames.button != .zero && frames.bar != .zero }
      // What he sees: the whole button over the bar's top edge with the gap between, and in from its right edge.
      #expect(frames.bar.height == 60, "width \(width)")
      #expect(frames.button.size == CGSize(width: 34, height: 34), "width \(width)")
      #expect(abs(frames.button.maxY - (frames.bar.minY - 10)) < 0.5, "width \(width): button \(frames.button), bar \(frames.bar)")
      #expect(abs(frames.button.maxX - (frames.bar.maxX - 28)) < 0.5, "width \(width): button \(frames.button), bar \(frames.bar)")
      #expect(!frames.button.intersects(frames.bar), "width \(width)")
    }
  }
}
