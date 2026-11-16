import SwiftUI

/// The detail column while several things are selected in a list (chats, notifications, meetings), with one look for
/// all of them, as Mail shows "3 messages selected": their icons stacked, how many, which ones, and what can be done.
/// SelectionSummaryGuardTests fails when a list builds its own.
struct SelectionSummary<Icons: View, Actions: View>: View {
  let title: String
  let lines: [String]
  @ViewBuilder let icons: Icons
  @ViewBuilder let actions: Actions

  /// How many names are listed before "and N more".
  static var shown: Int { 6 }

  var body: some View {
    VStack(spacing: 18) {
      HStack(spacing: -10) { icons }.accessibilityHidden(true)
      Text(title).font(.title2.weight(.semibold))
      VStack(spacing: 4) {
        ForEach(Array(lines.prefix(Self.shown).enumerated()), id: \.offset) { _, l in
          Text(l).foregroundStyle(.secondary).lineLimit(1)
        }
        if lines.count > Self.shown {
          Text("and \(lines.count - Self.shown) more").foregroundStyle(.tertiary)
        }
      }
      .frame(maxWidth: 460)
      actions
    }
    .padding(30)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// An icon in a SelectionSummary's stack: a ring of the window's colour parts it from the one behind.
extension View {
  func selectionStackIcon() -> some View { background(Circle().fill(.background)).overlay(Circle().strokeBorder(.background, lineWidth: 2)) }
}
