import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.inspector
// iOS only: what the chat is about, as a sheet from its title (the Mac's inspector is a column beside the chat that
// shows one of these at a time; Android's chat info page opens from its header the same way): the meetings it is
// about, the chats it was made from, the people its replies name, the skills it taught and its files. Each opens the
// iPhone's own page for it (MeetingScreen, PersonScreen, SkillScreen, FilesScreen) inside the sheet.
struct ChatInspectorSheet: View {
  let store: Store
  let chat: Chat
  /// Opens another chat (one this chat was made from); the sheet closes first.
  let open: (Int64) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var recordings: [Recording] = []

  private var chatAbout: ChatAbout { ChatAbout(chat: chat, messages: store.timeline(chat.id)) }

  var body: some View {
    let about = chatAbout
    NavigationStack {
      List {
        Section {
          HStack(spacing: 12) {
            AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 48)
            Text(chat.displayTitle).font(.title3.weight(.semibold)).lineLimit(2)
          }
          .padding(.vertical, 4)
        }
        // feature: chat.meeting_context
        if !about.meetingIds.isEmpty {
          Section(about.meetingIds.count == 1 ? String(localized: "Meeting") : String(localized: "Meetings")) {
            ForEach(about.meetingIds, id: \.self) { id in
              if let r = recordings.first(where: { $0.id == id }) {
                NavigationLink { MeetingScreen(store: store, recording: r) } label: { MeetingRow(recording: r, summary: nil) }
              } else {
                NavigationLink(value: MeetingRoute(id: id)) { Label("Meeting", systemImage: "waveform") }
              }
            }
          }
        }
        if !about.sourceChatIds.isEmpty {
          Section("Made From") {
            ForEach(about.sourceChatIds, id: \.self) { id in
              if let c = store.chat(id) {
                Button { dismiss(); open(id) } label: {
                  HStack(spacing: 10) {
                    AvatarView(avatar: c.avatar, title: c.displayTitle, size: 30)
                    Text(c.displayTitle).foregroundStyle(.primary).lineLimit(1)
                  }
                }
              } else {
                Label("A chat no longer here", systemImage: "bubble.left.and.bubble.right").foregroundStyle(.secondary)
              }
            }
          }
        }
        if !about.people.isEmpty {
          Section("People") {
            ForEach(about.people) { p in
              NavigationLink(value: PersonRoute(id: p.id, name: p.name)) { Label(p.name, systemImage: "person.crop.circle") }
            }
          }
        }
        // feature: chat.skill_notices
        if !about.skills.isEmpty {
          Section("Learned Here") {
            ForEach(about.skills) { s in
              NavigationLink(value: SkillRoute(name: s.name, at: s.at)) { Label(s.name, systemImage: "graduationcap") }
            }
          }
        }
        Section {
          NavigationLink { FilesScreen(store: store, chat: chat) } label: { Label("Files in This Chat", systemImage: "paperclip") }
        }
      }
      .navigationTitle("About This Chat")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
      .navigationDestination(for: MeetingRoute.self) { r in MeetingLoader(store: store, route: r) }
      .navigationDestination(for: PersonRoute.self) { r in PersonScreen(store: store, route: r) }
      .navigationDestination(for: SkillRoute.self) { r in SkillScreen(store: store, route: r) }
    }
    .task {
      guard !chatAbout.meetingIds.isEmpty, recordings.isEmpty else { return }
      recordings = (try? await store.backend.recordings()) ?? []
    }
  }
}

// feature: chat.meeting_context
// iOS only: the shared ChatContextBar over the iPhone's chat, with the meetings it names read here and a meeting's page
// pushed onto the chat's own stack (the Mac's opens the meeting in its inspector column); a source chat opens in Chats.
struct ChatMeetingBar: View {
  let store: Store
  let chat: Chat
  let open: (Int64) -> Void
  @State private var recordings: [Recording] = []
  @State private var meeting: MeetingRoute?

  var body: some View {
    ChatContextBar(store: store, chat: chat, recording: { id in recordings.first { $0.id == id } }, load: { await load() },
                   openMeeting: { meeting = MeetingRoute(id: $0) }, openChat: open)
      .navigationDestination(item: $meeting) { r in MeetingLoader(store: store, route: r) }
      .task(id: chat.id) { await demo() }
  }

  private func load() async {
    guard recordings.isEmpty, let all = try? await store.backend.recordings() else { return }
    recordings = all
  }

  /// The captures' "chat-meeting": the demo chat's first meeting opened from its bar.
  private func demo() async {
    guard PhoneLaunch.current.screen == "chat-meeting", store.backend is DemoBackend, let id = chat.meetingIds.first else { return }
    try? await Task.sleep(for: .milliseconds(800))
    meeting = MeetingRoute(id: id)
  }
}

// feature: chat.inspector, chat.message_actions
// iOS only: the iPhone chat's details sheet, and the captures that open it, pick messages or show a "Learned" notice
// (the Mac's inspector and Select mode are its window's column and its AppKit list's).
struct ChatAboutSheets: ViewModifier {
  let store: Store
  let chatId: Int64
  @Binding var inspecting: Bool
  @Binding var picked: Set<Int64>?
  let open: (Int64) -> Void

  func body(content: Content) -> some View {
    content
      .sheet(isPresented: $inspecting) {
        if let chat = store.chat(chatId) {
          ChatInspectorSheet(store: store, chat: chat) { id in open(id) }
        }
      }
      .task(id: chatId) { await demo() }
  }

  /// "chat-inspector" the details sheet open, "chat-select" Select mode with the last two replies picked, "chat-skill"
  /// the chat with a "Learned" notice (its skill's name a link).
  private func demo() async {
    guard let screen = PhoneLaunch.current.screen, store.backend is DemoBackend else { return }
    if screen == "chat-skill" {
      let notice = store.chats.first { !SkillNotice.names($0.lastMessage?.text ?? "").isEmpty }
      if let notice, notice.id != chatId { open(notice.id) }
      return
    }
    guard screen == "chat-inspector" || screen == "chat-select" else { return }
    for _ in 0..<50 where store.timeline(chatId).isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
    try? await Task.sleep(for: .milliseconds(600))
    if screen == "chat-inspector" { inspecting = true }
    else { picked = Set(store.timeline(chatId).filter { $0.fromBot && $0.id > 0 }.suffix(2).map(\.id)) }
  }
}
