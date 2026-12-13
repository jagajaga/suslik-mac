import SwiftUI
import AppKit
import SuslikKit

/// Whether the chat is scrolled to its top or its end.
struct ScrollEdges: Equatable {
  var top: Bool
  var bottom: Bool
}

/// A scroll the chat is asked for (a message, or the end when nil); each request is new, even to the same place.
struct ScrollRequest: Equatable {
  var message: Int64?
  var anchor: UnitPoint = .bottom
  /// Scrolled to smoothly (a jump, the button), or at once (where the chat opens).
  var animated = true
  let token = UUID()
}

/// "Today", "Yesterday", "Mon 10 Nov" between the days of a chat, as Messages has them.
struct DaySeparator: View {
  let text: String
  var body: some View {
    Text(text)
      .font(.caption.weight(.semibold))
      .foregroundStyle(.secondary)
      .frame(maxWidth: .infinity)
      .padding(.top, 4)
      .accessibilityAddTraits(.isHeader)
  }
}

// feature: chat.reading_position
/// The line above the first reply he has not read.
struct UnreadSeparator: View {
  var body: some View {
    HStack(spacing: 10) {
      line
      Text("New Messages").font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor).fixedSize()
      line
    }
    .accessibilityElement(children: .combine)
  }

  private var line: some View { Rectangle().fill(Color.accentColor.opacity(0.45)).frame(height: 1) }
}

extension View {
  /// [content] above this view's top edge, [gap] over it and [trailing] in from its right edge (the chat's jump-to-end
  /// button over the composer). It hangs from a line of no height along the top edge: an alignment guide moved on a
  /// conditional overlay was ignored on macOS 26, and the button sat on the composer, over the microphone (Looks run
  /// 43946103820, 8-favourites). HangingAboveTests holds it to its place at several widths.
  func hangingAbove(trailing: CGFloat, gap: CGFloat, @ViewBuilder content: () -> some View) -> some View {
    overlay(alignment: .top) {
      Color.clear.frame(height: 0).frame(maxWidth: .infinity)
        .overlay(alignment: .bottomTrailing) { content().padding(.trailing, trailing).padding(.bottom, gap) }
    }
  }
}

/// Back to the newest message, with how many replies came while he was reading further up.
struct ScrollDownButton: View {
  let count: Int
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Image(systemName: "chevron.down")
        .font(.body.weight(.semibold))
        .frame(width: 34, height: 34)
        .contentShape(Circle())
    }
    .buttonStyle(.plain)
    .glassEffect(.regular.interactive(), in: .circle)
    .overlay(alignment: .topTrailing) {
      if count > 0 {
        Text(count > 99 ? "99+" : "\(count)")
          .font(.caption2.weight(.bold)).monospacedDigit()
          .foregroundStyle(.white)
          .padding(.horizontal, 5).frame(minWidth: 18, minHeight: 18)
          .background(Capsule().fill(Color.accentColor))
          .offset(x: 6, y: -6)
      }
    }
    .help(count > 0 ? "\(count) new" : "Scroll to the newest message")
    .accessibilityLabel(count > 0 ? "Scroll to the newest message, \(count) new" : "Scroll to the newest message")
  }
}
