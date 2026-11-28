import SwiftUI

// Pieces several screens share, so the same kind of thing looks the same everywhere: what Суслик suggests above a list
// (a folder's suggestion, Tidy up), a bar across the top of a chat (where it came from, a hint, what was just done), and
// a row to tick among several (a checklist card's items, Tidy up's chats).

// feature: chats.folders.suggestions
/// Something Суслик suggests about the list on screen, above its rows (as Mail shows what it found above a mailbox):
/// its icon, what it proposes, a quieter line under it, and its buttons, on a tinted rounded card.
public struct SuggestionBanner<Actions: View>: View {
  public let icon: String
  public let title: String
  public let detail: String
  /// Lines the detail may take before it is cut.
  public var detailLines: Int = 1
  /// Something is under way (Tidy up's combines): a small spinner stands where the icon is.
  public var busy = false
  @ViewBuilder public let actions: Actions

  public init(icon: String, title: String, detail: String, detailLines: Int = 1, busy: Bool = false, @ViewBuilder actions: () -> Actions) {
    self.icon = icon; self.title = title; self.detail = detail; self.detailLines = detailLines; self.busy = busy; self.actions = actions()
  }

  public var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Group {
        if busy { ProgressView().controlSize(.small) } else { Image(systemName: icon).font(.title3).foregroundStyle(.tint) }
      }
      .frame(width: 24)
      VStack(alignment: .leading, spacing: 6) {
        Text(title).font(.headline).lineLimit(2)
        if !detail.isEmpty {
          Text(detail).font(.subheadline).foregroundStyle(.secondary).lineLimit(detailLines)
        }
        HStack(spacing: 8) { actions }
          .controlSize(.small)
      }
      Spacer(minLength: 0)
    }
    .padding(.vertical, 6)
    .padding(.horizontal, 10).padding(.vertical, 4)
    .background(RoundedRectangle(cornerRadius: 10).fill(.tint.opacity(0.08)))
    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(.tint.opacity(0.25)))
  }
}

// feature: chat.meeting_context
/// A bar across the top of a chat, over its messages (as the phone's pinned bar): where the chat came from, a hint
/// about it, what was just done to it. The bar's look; what is in it is the caller's.
public struct ChatTopBar<Content: View>: View {
  @ViewBuilder public let content: Content
  public init(@ViewBuilder content: () -> Content) { self.content = content() }

  public var body: some View {
    // Leading, without a spacer of its own: a Spacer in the content pushes what follows it to the bar's far end.
    HStack(spacing: 8) {
      content
    }
    .padding(.horizontal, 16).padding(.vertical, 6)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.bar)
    .overlay(alignment: .bottom) { Divider() }
  }
}

/// A row to tick among several: its title, a quieter line under it, something short on the right (a date, "2 days
/// ago"); a checkbox on the Mac, a round tick on the iPhone.
public struct ChoiceRow: View {
  @Binding public var isOn: Bool
  public let title: String
  public var detail: String?
  public var meta: String?

  public init(isOn: Binding<Bool>, title: String, detail: String? = nil, meta: String? = nil) {
    _isOn = isOn; self.title = title; self.detail = detail; self.meta = meta
  }

  public var body: some View {
    Toggle(isOn: $isOn) {
      HStack(alignment: .firstTextBaseline) {
        VStack(alignment: .leading, spacing: 1) {
          Text(title).fixedSize(horizontal: false, vertical: true)
          if let detail { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true) }
        }
        Spacer(minLength: 8)
        if let meta { Text(meta).font(.caption).foregroundStyle(.secondary) }
      }
    }
    .choiceToggle()
  }
}
