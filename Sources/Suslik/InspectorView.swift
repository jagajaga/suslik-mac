import SwiftUI
import SuslikKit

/// What the chat's inspector (the right-hand panel) shows.
enum InspectorTarget: Hashable {
  case files, person(String), meeting(String)
  /// A learned skill at a change (ms), from a "💾 Learned" notice.
  case skill(String, Int64?)
}

extension InspectorTarget {
  /// What the inspector shows once another chat is beside it. A meeting, a person or a skill was opened from the chat
  /// before and stayed there under the next one ("Kick-off meeting" beside the archived book club: Looks run 43946103820,
  /// 20-archive): the next chat's own meeting when a meeting was shown and it has one, else its files.
  func carried(to chat: Chat) -> InspectorTarget {
    switch self {
    case .files: .files
    case .meeting(let id): chat.meetingIds.contains(id) ? self : chat.meetingIds.first.map { .meeting($0) } ?? .files
    case .person, .skill: .files
    }
  }
}

/// The backend, for views deep in the tree that fetch pictures (avatars).
private struct BackendKey: EnvironmentKey { static let defaultValue: Backend? = nil }
extension EnvironmentValues {
  var backend: Backend? {
    get { self[BackendKey.self] }
    set { self[BackendKey.self] = newValue }
  }
}

/// A person: the dossier's summary, last contact, open threads both ways, sourced facts, contacts.
struct PersonInspector: View {
  let store: Store
  let pid: String
  @State private var person: PersonDossier?
  @State private var error: String?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if let p = person {
          HStack(spacing: 12) {
            AvatarView(avatar: Avatar(color: "#3E7BFA"), title: p.name, size: 48)
            VStack(alignment: .leading, spacing: 2) {
              Text(p.name).font(.title3.weight(.semibold))
              Text(counts(p)).font(.caption).foregroundStyle(.secondary)
            }
          }
          if let d = p.dossier {
            if !d.summary.isEmpty { Text(d.summary).fixedSize(horizontal: false, vertical: true) }
            if let lc = d.lastContact {
              InspectorSection("Last contact") {
                Label { Text("\(lc.about) · \(When.isoDay(lc.date))") } icon: { Image(systemName: lc.kind == "meeting" ? "person.2.wave.2" : "bubble.left") }
              }
            }
            if !d.threads.isEmpty {
              InspectorSection("Open threads") {
                ForEach(d.threads, id: \.self) { t in
                  Label { Text(t.text) } icon: {
                    Image(systemName: t.who == "them" ? "arrow.down.left" : "arrow.up.right").foregroundStyle(Color.accentColor)
                  }
                  .help(t.who == "them" ? "They owe you" : "You owe them")
                }
              }
            }
            if !d.facts.isEmpty {
              InspectorSection("Facts") {
                ForEach(d.facts, id: \.self) { f in
                  VStack(alignment: .leading, spacing: 2) {
                    Text(f.text)
                    Text(f.sources.compactMap { p.source($0).map { s in [s.title, s.date.map(When.isoDay)].compactMap { $0 }.joined(separator: ", ") } }.joined(separator: " · "))
                      .font(.caption).foregroundStyle(.secondary)
                  }
                }
              }
            }
            if !d.topics.isEmpty {
              InspectorSection("Topics") { FlowRow(spacing: 6) { ForEach(d.topics, id: \.self) { Chip(text: $0.text) } } }
            }
          } else {
            Label(p.status == "building" ? "Putting the dossier together…" : "Nothing on this person yet.",
                  systemImage: p.status == "building" ? "hourglass" : "person.crop.circle.badge.questionmark")
              .foregroundStyle(.secondary)
          }
          if !p.contacts.isEmpty {
            InspectorSection("Contacts") {
              ForEach(p.contacts, id: \.self) { c in
                Label { Text(c.value).textSelection(.enabled) } icon: {
                  Image(systemName: c.kind == "email" ? "envelope" : c.kind == "phone" ? "phone" : "paperplane")
                }
              }
            }
          }
        } else if let error {
          ContentUnavailableView("Can't show this person", systemImage: "person.crop.circle.badge.exclamationmark", description: Text(error))
        } else {
          ProgressView().frame(maxWidth: .infinity)
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .task(id: pid) { await load() }
  }

  private func counts(_ p: PersonDossier) -> String {
    return p.counts.filter { $0.value > 0 }.sorted { $0.key < $1.key }.map { k, n in
      switch k {
      case "meetings": String(localized: "\(n) meetings")
      case "notes": String(localized: "\(n) notes")
      case "chats": String(localized: "\(n) chats")
      case "mail": String(localized: "\(n) emails")
      case "telegram": String(localized: "\(n) Telegram chats")
      case "memory": String(localized: "\(n) memories")
      default: "\(n) \(k)"
      }
    }.joined(separator: " · ")
  }

  private func load() async {
    for attempt in 0..<10 {
      do {
        let p = try await store.backend.dossier(pid: pid)
        person = p
        guard p.status == "building", attempt < 9 else { return }
        try? await Task.sleep(nanoseconds: 3_000_000_000)  // the gateway builds it in the background
      } catch { self.error = (error as? GatewayError)?.message ?? error.localizedDescription; return }
    }
  }
}

// feature: chat.meeting_context
/// A meeting: when, how long, where; summary, key points, decisions, action items, who spoke and how much.
struct MeetingInspector: View {
  let store: Store
  let id: String
  let openPerson: (String) -> Void
  @State private var meeting: MeetingDetail?
  @State private var error: String?

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 18) {
        if let m = meeting {
          VStack(alignment: .leading, spacing: 4) {
            Text(m.title).font(.title3.weight(.semibold))
            Text(when(m)).font(.callout).foregroundStyle(.secondary)
          }
          if !m.description.isEmpty { Text(m.description).fixedSize(horizontal: false, vertical: true) }
          if !m.keyPoints.isEmpty { InspectorSection("Key points") { ForEach(m.keyPoints, id: \.self) { Bullet(text: $0) } } }
          if !m.decisions.isEmpty {
            InspectorSection("Decisions") {
              ForEach(m.decisions, id: \.self) { d in Label(d, systemImage: "checkmark.seal").labelStyle(GreenIcon()) }
            }
          }
          if !m.actions.isEmpty {
            InspectorSection("Action items") {
              ForEach(m.actions, id: \.self) { a in
                VStack(alignment: .leading, spacing: 1) {
                  Label(a.task, systemImage: "circle").labelStyle(GreenIcon())
                  Text([a.owner, a.due].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                    .padding(.leading, 26)
                }
              }
            }
          }
          if !m.speakers.isEmpty {
            InspectorSection("People") {
              let total = max(1, m.talk.values.reduce(0, +))
              ForEach(m.speakers) { s in
                let row = SpeakerRow(speaker: s, share: (m.talk[s.speaker] ?? 0) / total, opens: s.person != nil && s.person != "owner")
                if let p = s.person, p != "owner" {
                  Button { openPerson(p) } label: { row }.buttonStyle(.plain)
                } else {
                  row
                }
              }
            }
          }
        } else if let error {
          ContentUnavailableView("Can't show this meeting", systemImage: "calendar.badge.exclamationmark", description: Text(error))
        } else {
          ProgressView().frame(maxWidth: .infinity)
        }
      }
      .padding(18)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .task(id: id) {
      do { meeting = try await store.backend.meeting(id: id) }
      catch { self.error = (error as? GatewayError)?.message ?? error.localizedDescription }
    }
  }

  private func when(_ m: MeetingDetail) -> String {
    var parts: [String] = []
    if let s = m.start { parts.append(s.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute())) }
    if let d = m.duration { parts.append(String(localized: "\(Int((d / 60).rounded())) min")) }
    if let p = m.place { parts.append(p) }
    return parts.joined(separator: " · ")
  }
}

/// One voice in a meeting: who, and their share of the talking.
private struct SpeakerRow: View {
  let speaker: MeetingDetail.Speaker
  let share: Double
  let opens: Bool
  var body: some View {
    HStack(spacing: 10) {
      AvatarView(avatar: Avatar(color: speaker.owner ? "#128C5B" : "#7A8B99"), title: speaker.label, size: 26)
      VStack(alignment: .leading, spacing: 3) {
        Text(speaker.owner ? String(localized: "\(speaker.label) (you)") : speaker.label).lineLimit(1)
        GeometryReader { g in
          Capsule().fill(Color.accentColor.opacity(0.7)).frame(width: max(4, g.size.width * share), height: 4)
        }
        .frame(height: 4)
      }
      Text("\(Int((share * 100).rounded()))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
      Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary).opacity(opens ? 1 : 0)
    }
    .contentShape(Rectangle())
    .help(opens ? String(localized: "Open \(speaker.label)") : "")
  }
}

struct InspectorSection<Content: View>: View {
  let title: String
  @ViewBuilder let content: Content
  init(_ title: LocalizedStringResource, @ViewBuilder content: () -> Content) { self.title = String(localized: title); self.content = content() }
  /// A title that is data (a skill's name), shown as it is.
  @_disfavoredOverload init(_ title: String, @ViewBuilder content: () -> Content) { self.title = title; self.content = content() }
  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Text(title.uppercased()).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
      content
    }
  }
}

private struct Bullet: View {
  let text: String
  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Circle().fill(Color.accentColor).frame(width: 5, height: 5).alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
      Text(text).fixedSize(horizontal: false, vertical: true)
    }
  }
}

private struct Chip: View {
  let text: String
  var body: some View {
    Text(text).font(.callout).padding(.horizontal, 10).padding(.vertical, 4)
      .background(Capsule().fill(Color.accentColor.opacity(0.12)))
  }
}

private struct GreenIcon: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      configuration.icon.foregroundStyle(Color.accentColor).frame(width: 18)
      configuration.title.fixedSize(horizontal: false, vertical: true)
    }
  }
}

// feature: chat.inspector
/// What the inspector column shows for the chat on screen: its files, a person, or a meeting (Esc closes it).
struct InspectorPanel: View {
  let store: Store
  let chat: Chat
  let target: InspectorTarget
  @Binding var inspector: InspectorTarget?
  @State private var files: FilesModel

  init(store: Store, chat: Chat, target: InspectorTarget, inspector: Binding<InspectorTarget?>) {
    self.store = store; self.chat = chat; self.target = target; _inspector = inspector
    let model = FilesModel(backend: store.backend, chatId: chat.id)
    model.meetingIds = chat.meetingIds
    _files = State(initialValue: model)
  }

  var body: some View {
    Group {
      switch target {
      case .person(let pid): PersonInspector(store: store, pid: pid)
      case .meeting(let id): MeetingInspector(store: store, id: id) { inspector = .person($0) }
      case .skill(let name, let at): SkillView(backend: store.backend, name: name, at: at)
      default: FilesBrowser(store: store, model: files, compact: true)
      }
    }
    .frame(maxHeight: .infinity, alignment: .top)
    .background { Button("Close") { inspector = nil }.keyboardShortcut(.cancelAction).hidden() }
  }
}
