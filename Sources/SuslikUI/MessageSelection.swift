import SwiftUI
import SuslikKit

/// The round checkbox before each message in Select mode.
public struct SelectionMark: View {
  let on: Bool
  public init(on: Bool) { self.on = on }
  public var body: some View {
    Image(systemName: on ? "checkmark.circle.fill" : "circle")
      .font(.title3)
      .foregroundStyle(on ? Color.accentColor : Color.secondary)
      .accessibilityLabel(on ? "Selected" : "Not selected")
  }
}

// feature: chat.message_actions
/// In place of the composer while messages are picked: what to do with them (the Mac's chat and the iPhone's).
public struct SelectionBar: View {
  let count: Int
  let text: String
  let copy: () -> Void
  let forward: () -> Void
  /// Add to Favourites (or take them out when all are in); nil where the chat does not offer it.
  var favourite: (() -> Void)?
  /// All the picked messages are in Favourites already: the button takes them out.
  var allFavourite = false
  let delete: () -> Void
  let done: () -> Void

  public init(count: Int, text: String, copy: @escaping () -> Void, forward: @escaping () -> Void,
              favourite: (() -> Void)? = nil, allFavourite: Bool = false,
              delete: @escaping () -> Void, done: @escaping () -> Void) {
    self.count = count; self.text = text; self.copy = copy; self.forward = forward
    self.favourite = favourite; self.allFavourite = allFavourite; self.delete = delete; self.done = done
  }

  public var body: some View {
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
        if let favourite {
          Button(action: favourite) {
            Label(allFavourite ? "Remove from Favourites" : "Add to Favourites", systemImage: allFavourite ? "star.slash" : "star")
          }
        }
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
