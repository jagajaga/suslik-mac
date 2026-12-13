import SwiftUI
import SuslikKit

// feature: chat.meeting_context
/// Over a chat made from others or about meetings: "From 2 chats" or "2 meetings · Nov 11", a menu of them to open
/// (as the phone's pinned bar). The app says what opening one does: the Mac shows the meeting in its inspector, the
/// iPhone opens the meeting's page; a source chat opens in the list.
public struct ChatContextBar: View {
  let store: Store
  let chat: Chat
  /// A meeting as the app has it listed (nil until its meetings are in).
  let recording: (String) -> Recording?
  /// Lists the meetings (once the bar shows them).
  let load: () async -> Void
  let openMeeting: (String) -> Void
  let openChat: (Int64) -> Void

  public init(store: Store, chat: Chat, recording: @escaping (String) -> Recording?, load: @escaping () async -> Void,
              openMeeting: @escaping (String) -> Void, openChat: @escaping (Int64) -> Void) {
    self.store = store; self.chat = chat; self.recording = recording; self.load = load
    self.openMeeting = openMeeting; self.openChat = openChat
  }

  public var body: some View {
    if !chat.meetingIds.isEmpty {
      bar {
        if chat.meetingIds.count == 1, let id = chat.meetingIds.first {
          Button { openMeeting(id) } label: { title(meetingsTitle, "waveform") }.buttonStyle(.plain)
        } else {
          Menu {
            ForEach(chat.meetingIds, id: \.self) { id in
              Button(meetingName(id)) { openMeeting(id) }
            }
          } label: { title(meetingsTitle, "waveform") }
          .menuStyle(.button).buttonStyle(.plain).fixedSize()
        }
      }
      .task { await load() }
    } else if !chat.sourceChatIds.isEmpty {
      bar {
        Menu {
          ForEach(chat.sourceChatIds, id: \.self) { id in
            Button(store.chat(id)?.displayTitle ?? String(localized: "A chat no longer here")) { openChat(id) }
              .disabled(store.chat(id) == nil)
          }
        } label: { title(String(localized: "From \(chat.sourceChatIds.count) chats"), "bubble.left.and.bubble.right") }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
      }
    }
  }

  private func bar(@ViewBuilder _ content: () -> some View) -> some View {
    ChatTopBar { content() }
  }

  private func title(_ text: String, _ icon: String) -> some View {
    HStack(spacing: 6) {
      Image(systemName: icon).foregroundStyle(Color.accentColor)
      Text(text).font(.callout.weight(.medium))
      Image(systemName: "chevron.down").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        .opacity(chat.meetingIds.count == 1 ? 0 : 1)
    }
    .contentShape(Rectangle())
  }

  private var meetingsTitle: String {
    let recs = chat.meetingIds.compactMap { recording($0) }
    let date = recs.compactMap(\.start).max().map { When.monthDay($0) }
    if chat.meetingIds.count == 1 {
      return ([String(localized: "Meeting"), date, recs.first?.duration.map(MeetingDetail.clock)].compactMap { $0 }).joined(separator: " · ")
    }
    return ([String(localized: "\(chat.meetingIds.count) meetings"), date].compactMap { $0 }).joined(separator: " · ")
  }

  private func meetingName(_ id: String) -> String {
    guard let r = recording(id) else { return String(localized: "Meeting") }
    return [r.displayTitle, When.short(r.start)].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}
