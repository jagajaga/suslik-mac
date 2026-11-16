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

// feature: chat.find
/// ⌘F in a chat, like Safari's find bar: the words, how many, previous and next, Done.
struct FindBar: View {
  @Bindable var find: FindModel
  let step: (Int) -> Void
  let done: () -> Void
  @FocusState private var focused: Bool

  var body: some View {
    VStack(spacing: 0) {
      HStack(spacing: 8) {
        TextField("Find in Chat", text: $find.query)
          .textFieldStyle(.roundedBorder)
          .focused($focused)
          .frame(maxWidth: 320)
          .onSubmit { step(NSEvent.modifierFlags.contains(.shift) ? 1 : -1) }
        Text(find.label)
          .font(.callout).foregroundStyle(.secondary).monospacedDigit()
          .frame(minWidth: 64, alignment: .leading)
        ControlGroup {
          Button { step(-1) } label: { Label("Previous", systemImage: "chevron.up") }
            .help("Earlier match (⌘G)")
          Button { step(1) } label: { Label("Next", systemImage: "chevron.down") }
            .help("Later match (⇧⌘G)")
        }
        .controlGroupStyle(.navigation)
        .disabled(find.hits.count < 2)
        .fixedSize()
        Spacer(minLength: 0)
        Button("Done", action: done)
          .keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 12).padding(.vertical, 6)
      Divider()
    }
    .background(.bar)
    .onAppear { focused = true }
  }
}

/// The round checkbox before each message in Select mode.
struct SelectionMark: View {
  let on: Bool
  var body: some View {
    Image(systemName: on ? "checkmark.circle.fill" : "circle")
      .font(.title3)
      .foregroundStyle(on ? Color.accentColor : Color.secondary)
      .accessibilityLabel(on ? "Selected" : "Not selected")
  }
}

// feature: chat.message_actions
/// In place of the composer while messages are picked: what to do with them.
struct SelectionBar: View {
  let count: Int
  let text: String
  let copy: () -> Void
  let forward: () -> Void
  let delete: () -> Void
  let done: () -> Void

  var body: some View {
    HStack(spacing: 14) {
      // The whole phrase where it fits, a shorter one beside an open inspector or in a narrow window: never cut off
      // ("2 messages…", Looks run 43946103820, 24-select).
      ViewThatFits(in: .horizontal) {
        Text(count == 0 ? "Select messages" : count == 1 ? "1 message selected" : "\(count) messages selected")
        Text(count == 0 ? "Select" : "\(count) selected")
        Text(verbatim: count == 0 ? "" : "\(count)")
      }
      .font(.callout.weight(.medium))
      .foregroundStyle(count == 0 ? .secondary : .primary)
      .lineLimit(1)
      Spacer(minLength: 8)
      Group {
        Button(action: copy) { Label("Copy", systemImage: "doc.on.doc") }
          .keyboardShortcut("c")
        Button(action: forward) { Label("Forward…", systemImage: "arrowshape.turn.up.right") }
        ShareLink(item: text) { Label("Share…", systemImage: "square.and.arrow.up") }
        Button(role: .destructive, action: delete) { Label("Delete…", systemImage: "trash") }
          .foregroundStyle(.red)
      }
      .labelStyle(.iconOnly)
      .buttonStyle(.borderless)
      .font(.title3)
      .disabled(count == 0)
      Button("Done", action: done)
        .keyboardShortcut(.cancelAction)
    }
    .padding(.horizontal, 16).padding(.vertical, 12)
    .glassEffect(.regular, in: .rect(cornerRadius: 22))
  }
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
