import SwiftUI

/// A row's first line: its name, its state and what can be done with it (Settings ▸ Connections, Memory's sources).
/// All on one line where they fit (the Mac, a large iPhone); where they do not (an iPhone SE), the action goes under
/// the name and state, and then the state under the name: a word is never broken in the middle ("Calen-dar", "Ac-
/// count…") and a name never cut ("Whats…").
public struct RowHeader<Title: View, Badge: View, Action: View>: View {
  let title: Title
  let badge: Badge
  let action: Action

  public init(@ViewBuilder title: () -> Title, @ViewBuilder badge: () -> Badge, @ViewBuilder action: () -> Action) {
    self.title = title(); self.badge = badge(); self.action = action()
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        title.fixedSize()
        badge
        Spacer(minLength: 8)
        action.fixedSize()
      }
      VStack(alignment: .leading, spacing: 6) {
        ViewThatFits(in: .horizontal) {
          HStack(alignment: .firstTextBaseline, spacing: 8) { title.fixedSize(); badge }
          VStack(alignment: .leading, spacing: 4) { title.fixedSize(horizontal: false, vertical: true); badge }
        }
        action
      }
    }
  }
}

/// A card's title and its state badge: side by side (the badge at the right) where both fit whole, the badge under the
/// title where they do not, so neither is ever cut ("Imported once · not updated automatically" on a narrow card).
public struct CardHeader<Title: View, Badge: View>: View {
  let title: Title
  let badge: Badge

  public init(@ViewBuilder title: () -> Title, @ViewBuilder badge: () -> Badge) {
    self.title = title(); self.badge = badge()
  }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        title.fixedSize()
        Spacer(minLength: 4)
        badge.fixedSize()
      }
      VStack(alignment: .leading, spacing: 4) {
        title
        badge.fixedSize(horizontal: false, vertical: true)
      }
    }
  }
}

/// Words and the button that goes with them (Memory's "Accounts … are in Settings ▸ Connections." and Open
/// Connections…): side by side where both fit, the button under the words where they do not.
public struct NoteWithAction<Note: View, Action: View>: View {
  let note: Note
  let action: Action

  public init(@ViewBuilder note: () -> Note, @ViewBuilder action: () -> Action) { self.note = note(); self.action = action() }

  public var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(alignment: .firstTextBaseline, spacing: 8) {
        note
        Spacer(minLength: 8)
        action.fixedSize()
      }
      .frame(minWidth: 420)
      VStack(alignment: .leading, spacing: 6) { note; action }
    }
  }
}
