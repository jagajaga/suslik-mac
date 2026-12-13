import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.meeting_context
/// Over a chat made from others or about meetings: "From 2 chats" or "2 meetings · Nov 11", a menu of them to open
/// (as the phone's pinned bar).
struct ChatContextBar: View {
  let store: Store
  let chat: Chat
  @Binding var inspector: InspectorTarget?
  @Environment(Sections.self) private var sections: Sections?

  var body: some View {
    if !chat.meetingIds.isEmpty {
      bar {
        if chat.meetingIds.count == 1, let id = chat.meetingIds.first {
          Button { inspector = inspector == .meeting(id) ? nil : .meeting(id) } label: { title(meetingsTitle, "waveform") }.buttonStyle(.plain)
        } else {
          Menu {
            ForEach(chat.meetingIds, id: \.self) { id in
              Button(meetingName(id)) { inspector = .meeting(id) }
            }
          } label: { title(meetingsTitle, "waveform") }
          .menuStyle(.button).buttonStyle(.plain).fixedSize()
        }
      }
      .task { await sections?.loadMeetings() }
    } else if !chat.sourceChatIds.isEmpty {
      bar {
        Menu {
          ForEach(chat.sourceChatIds, id: \.self) { id in
            Button(store.chat(id)?.displayTitle ?? String(localized: "A chat no longer here")) { NotificationCenter.default.post(name: .suslikShow, object: "chat:\(id)") }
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
    let recs = chat.meetingIds.compactMap { sections?.recording($0) }
    let date = recs.compactMap(\.start).max().map { When.monthDay($0) }
    if chat.meetingIds.count == 1 {
      return ([String(localized: "Meeting"), date, recs.first?.duration.map(MeetingDetail.clock)].compactMap { $0 }).joined(separator: " · ")
    }
    return ([String(localized: "\(chat.meetingIds.count) meetings"), date].compactMap { $0 }).joined(separator: " · ")
  }

  private func meetingName(_ id: String) -> String {
    guard let r = sections?.recording(id) else { return String(localized: "Meeting") }
    return [r.displayTitle, When.short(r.start)].filter { !$0.isEmpty }.joined(separator: " · ")
  }
}
