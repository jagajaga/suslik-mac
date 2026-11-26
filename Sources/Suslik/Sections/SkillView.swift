import SwiftUI
import SuslikKit
import SuslikUI

// feature: skills
/// A learned skill, from a "💾 Learned" notice: what changed (added lines marked, removed ones struck through), then the
/// whole skill.
struct SkillView: View {
  let backend: Backend
  let name: String
  let at: Int64?
  @State private var page: SkillPage?
  @State private var error: String?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let p = page {
          VStack(alignment: .leading, spacing: 4) {
            Text("Learned skill" + (p.archived ? " · archived" : "")).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            Text(p.heading).font(.title3.weight(.semibold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            Text(meta(p)).font(.caption).foregroundStyle(.secondary)
          }
          if !p.description.isEmpty { SelectableText(text: Markdown.inline(p.description)) }
          if let c = p.change {
            InspectorSection(p.changeTitle) {
              Text(counts(c)).font(.caption).italic().foregroundStyle(.secondary)
              let lines = p.shownDiff
              if !lines.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                  ForEach(Array(lines.enumerated()), id: \.offset) { _, l in line(l) }
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.04)))
              }
            }
          }
          InspectorSection("The skill") { MarkdownView(text: p.body) }
        } else if let error {
          ContentUnavailableView("Can't show this skill", systemImage: "brain", description: Text(error))
        } else {
          ProgressView().frame(maxWidth: .infinity)
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .task(id: "\(name)-\(at ?? 0)") {
      do { page = try await backend.skill(name, at: at) } catch { self.error = Sections.message(error) }
    }
  }

  @ViewBuilder private func line(_ l: SkillPage.Shown) -> some View {
    switch l.kind {
    case .gap: Divider().padding(.vertical, 4)
    case .added:
      Text(l.text).fontWeight(l.heading ? .semibold : .regular)
        .padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color.green.opacity(0.18)))
        .accessibilityLabel("Added: \(l.text)")
    case .removed:
      Text(l.text).strikethrough().foregroundStyle(.secondary).fontWeight(l.heading ? .semibold : .regular)
        .padding(.horizontal, 4).frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 3).fill(Color.red.opacity(0.10)))
        .accessibilityLabel("Removed: \(l.text)")
    case .same:
      Text(l.text).fontWeight(l.heading ? .semibold : .regular).foregroundStyle(.secondary).padding(.horizontal, 4)
    }
  }

  private func meta(_ p: SkillPage) -> String {
    var parts: [String] = []
    if p.heading != p.name { parts.append(p.name) }
    if p.archived { parts.append("Archived") }
    if p.updatedAt > 0 { parts.append("Updated " + When.long(Date(timeIntervalSince1970: p.updatedAt / 1000))) }
    if p.versions > 1 { parts.append("\(p.versions) versions") }
    return parts.joined(separator: " · ")
  }

  private func counts(_ c: SkillPage.Change) -> String {
    var parts = [When.long(Date(timeIntervalSince1970: c.at / 1000))]
    if !c.created {
      parts.append(String(localized: "\(c.added) lines added"))
      parts.append(String(localized: "\(c.removed) removed"))
    }
    return parts.joined(separator: " · ")
  }
}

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
            Button(store.chat(id)?.displayTitle ?? "Chat \(id)") { NotificationCenter.default.post(name: .suslikShow, object: "chat:\(id)") }
              .disabled(store.chat(id) == nil)
          }
        } label: { title(String(localized: "From \(chat.sourceChatIds.count) chats"), "bubble.left.and.bubble.right") }
        .menuStyle(.button).buttonStyle(.plain).fixedSize()
      }
    }
  }

  private func bar(@ViewBuilder _ content: () -> some View) -> some View {
    HStack(spacing: 8) {
      content()
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 16).padding(.vertical, 6)
    .frame(maxWidth: .infinity)
    .background(.bar)
    .overlay(alignment: .bottom) { Divider() }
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
    let date = recs.compactMap(\.start).max().map { $0.formatted(.dateTime.month(.abbreviated).day()) }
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
