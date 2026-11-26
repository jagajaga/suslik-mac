import AppKit
import SwiftUI
import SuslikKit

/// The sections beside the chats, as sidebar places (Mail's layout: the place, its list, the item).
enum SectionPlace: String, CaseIterable, Hashable {
  case inbox, meetings, people, graphs, memory, notes, map

  var title: String {
    switch self {
    case .inbox: String(localized: "Inbox")
    case .meetings: String(localized: "Meetings")
    case .people: String(localized: "People")
    case .graphs: String(localized: "Graphs")
    case .memory: String(localized: "Memory")
    case .notes: String(localized: "Notes")
    case .map: String(localized: "Map")
    }
  }

  var icon: String {
    switch self {
    case .inbox: "tray"
    case .meetings: "waveform"
    case .people: "person.2"
    case .graphs: "point.3.connected.trianglepath.dotted"
    case .memory: "brain"
    case .notes: "note.text"
    case .map: "map"
    }
  }
}

/// The recording page's tabs.
enum RecordingTab: String, CaseIterable, Identifiable {
  case summary, transcript, people, notes
  var id: String { rawValue }
  var title: String {
    switch self {
    case .summary: String(localized: "Summary")
    case .transcript: String(localized: "Transcript")
    case .people: String(localized: "People")
    case .notes: String(localized: "Notes")
    }
  }
}

/// The person page's tabs.
enum PersonTab: String, CaseIterable, Identifiable {
  case overview, meetings, chats, notes
  var id: String { rawValue }
  var title: String {
    switch self {
    case .overview: String(localized: "Overview")
    case .meetings: String(localized: "Meetings")
    case .chats: String(localized: "Chats")
    case .notes: String(localized: "Notes")
    }
  }
}

/// What the sections hold: the inbox (its count is the sidebar badge), the meetings, people and the notes' places, and
/// what is selected in each (kept while the owner goes to his chats and back).
@MainActor @Observable
final class Sections {
  let store: Store
  var backend: Backend { store.backend }

  /// Every voice change being made (naming, not, undo, similar voices), app-wide: rows, banners and the sidebar's
  /// activity read it. feature: meetings.voice_naming_progress
  let naming: NamingActivity
  /// The change whose progress sheet is open (right after a pick, or from its banner or row).
  var namingSheet: NamingSheetTarget?
  /// The Graphs section (owner only). feature: graphs
  let graphs: GraphsModel
  /// The Memory page's part picked in its list (the page scrolls to it). feature: memory.page
  var memoryPart: MemoryPart?

  /// A naming as the naming sheet starts it: shown at once, and its progress sheet over the page once the naming
  /// sheet has gone (as the phone opens its progress sheet after a pick).
  func startNaming(_ request: NamingRequest, label: String, optimistic: String) {
    let id = naming.start(request, label: label, optimistic: optimistic)
    Task {
      try? await Task.sleep(nanoseconds: 450_000_000)
      if naming.job(id) != nil { namingSheet = NamingSheetTarget(id: id) }
    }
  }

  init(store: Store) {
    self.store = store
    naming = NamingActivity(backend: store.backend, defaults: LaunchOptions.current.demo ? nil : .standard)
    graphs = GraphsModel(store: store, defaults: LaunchOptions.current.demo ? nil : .standard)
    store.onInbox = { [weak self] id in Task { await self?.inboxArrived(id) } }
    // A naming still running when the app quit (or started on another device) shows its progress from the start.
    Task { [naming] in await naming.adopt() }
  }

  static func message(_ e: Error) -> String {
    if let g = e as? GatewayError {
      if g.status == 403 { return String(localized: "Only the owner can see this.") }
      if g.status == 501 || g.status == 503 { return String(localized: "This is not set up on the server.") }
      return g.message
    }
    return e.localizedDescription
  }

  // MARK: inbox

  var inbox: [InboxItem] = []
  var inboxError: String?
  var inboxSelection: String?
  /// Every notification selected (⌘-click, ⇧-click, ⌘A); `inboxSelection` is the one clicked last.
  /// feature: inbox.multiselect
  var inboxChosen: Set<String> = []
  var inboxUnread: Int { inbox.filter { !$0.read }.count }

  func loadInbox() async {
    do { inbox = try await backend.inbox(); inboxError = nil } catch { inboxError = Sections.message(error) }
  }

  func inboxArrived(_ id: String) async {
    guard let item = try? await backend.inboxItem(id) else { return }
    inbox.removeAll { $0.id == id }
    inbox.insert(item, at: 0)
  }

  func markRead(_ id: String) {
    guard let i = inbox.firstIndex(where: { $0.id == id }), !inbox[i].read else { return }
    inbox[i].read = true
    Task { try? await backend.inboxRead(id) }
  }

  // feature: inbox.multiselect
  /// Several notifications read at once (a selection, or Mark All as Read): shown read now, and each one the server
  /// refuses is unread again.
  func markRead(_ ids: Set<String>) async {
    let unread = inbox.filter { ids.contains($0.id) && !$0.read }.map(\.id)
    guard !unread.isEmpty else { return }
    for i in inbox.indices where unread.contains(inbox[i].id) { inbox[i].read = true }
    let backend = backend
    let failed = await withTaskGroup(of: String?.self) { g in
      for id in unread { g.addTask { do { try await backend.inboxRead(id); return nil } catch { return id } } }
      var out: Set<String> = []
      for await r in g { if let r { out.insert(r) } }
      return out
    }
    guard !failed.isEmpty else { return }
    for i in inbox.indices where failed.contains(inbox[i].id) { inbox[i].read = false }
    NSSound.beep()
  }

  func markAllRead() async { await markRead(Set(inbox.map(\.id))) }

  func dismiss(_ ids: Set<String>) {
    // As in Mail: the selection moves to the next item.
    let first = inbox.firstIndex { ids.contains($0.id) }
    inbox.removeAll { ids.contains($0.id) }
    if let s = inboxSelection, ids.contains(s) {
      inboxSelection = first.flatMap { inbox.indices.contains($0) ? inbox[$0].id : inbox.last?.id }
    }
    inboxChosen = inboxSelection.map { [$0] } ?? []
    for id in ids { Task { try? await backend.inboxDismiss(id) } }
  }

  /// Opens what an item leads to: its link (in the app, or the browser), or the chat it starts.
  func open(_ item: InboxItem) async {
    markRead(item.id)
    do {
      switch try await backend.inboxOpen(item.id) {
      case .target(let t): Sections.follow(t)
      case .chat(let id): await showChat(id)
      }
    } catch { inboxError = Sections.message(error); NSSound.beep() }
  }

  /// A chat the server just made: waits for it to be in the list, then opens it.
  func showChat(_ id: Int64, message: Int64? = nil) async {
    if store.chat(id) == nil { await store.refresh() }
    for _ in 0..<15 where store.chat(id) == nil { try? await Task.sleep(nanoseconds: 200_000_000) }
    NotificationCenter.default.post(name: .suslikShow, object: "chat:\(id)" + (message.map { ":\($0)" } ?? ""))
  }

  func reply(_ item: InboxItem, text: String) async -> Bool {
    do {
      let m = try await backend.inboxReply(item.id, text: text)
      markRead(item.id)
      await showChat(m.chatId)
      return true
    } catch { inboxError = Sections.message(error); return false }
  }

  func act(_ item: InboxItem, _ action: InboxItem.Action) async {
    do {
      let m = try await backend.inboxAction(item.id, action: action.id)
      markRead(item.id)
      await showChat(m.chatId)
    } catch { inboxError = Sections.message(error); NSSound.beep() }
  }

  /// A link from anywhere: suslik:// opens in the app, anything else in the browser.
  static func follow(_ link: String) {
    guard let url = URL(string: link) else { return }
    if let l = SuslikLink(url) {
      if case .inbox = l { return }
      NotificationCenter.default.post(name: .suslikShow, object: l.showTarget)
    } else {
      NSWorkspace.shared.open(url)
    }
  }

  // MARK: meetings

  var recordings: [Recording] = []
  var meetingsLoaded = false
  var meetingsError: String?
  var summaries: [String: String] = [:]
  var meetingSelection: Set<String> = []
  /// Meetings to save or share as Markdown files: RootView shows the sheet that asks what to put in them.
  /// feature: meetings.export
  var exportRequest: MeetingExportUI.Request?
  var recordingTab: RecordingTab = .summary
  /// A moment to open a recording at (a search hit in its transcript): the transcript, played from there. feature: search.universal
  var meetingSeek: MeetingSeek?
  /// A moment to play from when the recording opens (a transcript file's line, a sample).
  var details: [String: MeetingDetail] = [:]

  /// When the list was last fetched: a list older than `meetingsMaxAge` is fetched again, so a meeting imported
  /// while the app runs (a Fireflies call, a phone recording) shows up without a relaunch.
  @ObservationIgnored private var meetingsLoadedAt: Date?
  static let meetingsMaxAge: TimeInterval = 30

  static func meetingsNeedLoad(force: Bool, loadedAt: Date?, now: Date) -> Bool {
    guard !force, let loadedAt else { return true }
    return now.timeIntervalSince(loadedAt) >= meetingsMaxAge
  }

  func loadMeetings(force: Bool = false) async {
    guard Self.meetingsNeedLoad(force: force, loadedAt: meetingsLoaded ? meetingsLoadedAt : nil, now: Date()) else { return }
    do {
      recordings = try await backend.recordings(); meetingsError = nil; meetingsLoaded = true; meetingsLoadedAt = Date()
    } catch { meetingsError = Sections.message(error) }
  }

  func recording(_ id: String) -> Recording? { recordings.first { $0.id == id } }

  /// The naming revision the kept details are from: a finished naming relabels other meetings too.
  @ObservationIgnored private var detailsRevision = 0

  /// A processed meeting's detail, kept once fetched.
  func detail(_ id: String, reload: Bool = false) async throws -> MeetingDetail {
    if detailsRevision != naming.revision { details = [:]; detailsRevision = naming.revision }
    if !reload, let d = details[id] { return d }
    let d = try await backend.recording(id)
    details[id] = d
    if summaries[id] == nil { summaries[id] = d.description.isEmpty ? d.keyPoints.first ?? "" : d.description }
    return d
  }

  /// The row's two lines of summary (fetched once per processed meeting).
  func loadSummary(_ r: Recording) async {
    guard r.done, summaries[r.id] == nil else { return }
    summaries[r.id] = ""
    _ = try? await detail(r.id)
  }

  /// "Ask Суслик" / "Discuss in a Chat": a new chat that has read these meetings.
  func discuss(_ ids: [String]) async {
    guard !ids.isEmpty else { return }
    do {
      let c = try await backend.discuss(recordingIds: ids, clientKey: "meetings-" + ids.sorted().joined(separator: "-").prefix(50))
      store.apply(.chat(c))
      await showChat(c.id)
    } catch { meetingsError = Sections.message(error); NSSound.beep() }
  }

  // MARK: people

  var people: [PersonEntry] = []
  var unknownVoices: [VoiceInfo] = []
  var peopleLoaded = false
  var peopleError: String?
  /// A person's id, or "voices" for the voices to name.
  var personSelection: String?
  var personTab: PersonTab = .overview

  func loadPeople(force: Bool = false) async {
    guard force || !peopleLoaded else { return }
    do {
      async let named = backend.people()
      async let unknown = backend.unknownVoices()
      people = try await named
      unknownVoices = (try? await unknown) ?? []
      peopleError = nil; peopleLoaded = true
    } catch { peopleError = Sections.message(error) }
  }

  /// "Chat About This Person": a chat that has read their meetings (a plain new chat when there are none).
  func chatAbout(personId: String, name: String, meetings: [String]) async {
    if meetings.isEmpty {
      if let c = await store.newChat() { NotificationCenter.default.post(name: .suslikShow, object: "chat:\(c.id)") }
      return
    }
    do {
      let c = try await backend.discuss(recordingIds: meetings, clientKey: "person:\(personId):\(meetings.count)")
      store.apply(.chat(c))
      await showChat(c.id)
    } catch { peopleError = Sections.message(error); NSSound.beep() }
  }

  // MARK: notes

  /// The note on the page: a vault note, or a document of the assistant's workspace (feature: notes).
  var noteTarget: NoteTarget?
  /// The vault note on the page (what the list selects); setting it opens that note.
  var notePath: String? {
    get { if case .vault(let p)? = noteTarget { p } else { nil } }
    set { noteTarget = newValue.map(NoteTarget.vault) }
  }
  /// Notes opened before this one by following links (the page's back button).
  var noteBack: [NoteTarget] = []
  var recent: [NoteRow] = Sections.loadRecent()

  func openNote(_ path: String, fromLink: Bool) { openNote(.vault(path), fromLink: fromLink) }

  func openNote(_ target: NoteTarget, fromLink: Bool) {
    if fromLink, let cur = noteTarget, cur != target { noteBack.append(cur) } else if !fromLink { noteBack = [] }
    noteTarget = target
  }

  /// Recent lists the vault's notes: a workspace document (also one a note link led to) is not one of them.
  func noteOpened(_ n: Note) {
    guard !n.isWorkspace else { return }
    recent.removeAll { $0.path == n.path }
    recent.insert(NoteRow(path: n.path, title: n.title, mtime: n.mtime), at: 0)
    recent = Array(recent.prefix(12))
    let rows = recent.map { ["path": $0.path, "title": $0.title, "mtime": String($0.mtime)] }
    UserDefaults.standard.set(rows, forKey: "notes.recent")
  }

  private static func loadRecent() -> [NoteRow] {
    guard !LaunchOptions.current.demo else { return [] }
    return ((UserDefaults.standard.array(forKey: "notes.recent") as? [[String: String]]) ?? []).compactMap { r in
      r["path"].map { NoteRow(path: $0, title: r["title"], mtime: Double(r["mtime"] ?? "") ?? 0) }
    }
  }

  // MARK: map

  var mapPlace: String?

  // MARK: links in

  /// `.suslikShow` targets of the sections: "inbox[:<id>]", "meeting:<id>[:<tab>]", "meetings", "person:<id>", "people",
  /// "voices", "note:<path>", "workspace:<path>", "notes", "map", "graphs[:<view>]", "graph-person:<id>", "graph-path:<id>",
  /// "graph-pick:<node id>" (the demo captures), "memory[:<part>]" (and "graphs:health", Data Health's old place). The
  /// place to show, or nil when the target is not one of these.
  func show(_ target: String) -> SectionPlace? {
    let kind = target.split(separator: ":", maxSplits: 1).first.map(String.init) ?? target
    let rest = target.count > kind.count + 1 ? String(target.dropFirst(kind.count + 1)) : nil
    switch kind {
    case "inbox":
      if let rest { inboxSelection = rest; markRead(rest) }
      return .inbox
    case "inbox-select":
      // Several notifications selected together (the demo captures).
      let ids = (rest ?? "").split(separator: ",").map(String.init)
      inboxSelection = ids.last; inboxChosen = Set(ids)
      return .inbox
    case "meetings": return .meetings
    case "meeting":
      guard let rest else { return .meetings }
      let parts = rest.split(separator: ":").map(String.init)
      meetingSelection = [parts[0]]
      if parts.count > 2, parts[1] == "at", let t = Double(parts[2]) {
        // "meeting:<id>:at:<seconds>": the transcript, at that moment.
        recordingTab = .transcript
        meetingSeek = MeetingSeek(id: parts[0], t: t)
      } else if parts.count > 1, let tab = RecordingTab(rawValue: parts[1]) { recordingTab = tab }
      return .meetings
    case "people": return .people
    case "demo-name" where LaunchOptions.current.demo:
      // "demo-name:<recording>:<speaker>:<name>[:<person id>]" or "demo-name:voice:<voice>:<name>": a naming started as
      // the sheet starts it (the demo captures).
      let p = (rest ?? "").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
      if p.count >= 3, p[0] == "voice" {
        naming.start(.nameVoice(voice: p[1], name: p[2], personId: nil), label: unknownVoices.first { $0.id == p[1] }?.label ?? "", optimistic: p[2])
      } else if p.count >= 3, let n = Int(p[1]) {
        let label = details[p[0]]?.speakers.first { $0.speaker == n }?.label ?? String(localized: "Speaker \(n + 1)")
        naming.start(.nameSpeaker(recording: p[0], speaker: n, name: p[2], personId: p.count > 3 ? p[3] : nil), label: label, optimistic: p[2])
      }
      return nil
    case "naming-sheet":
      // The progress sheet of the meeting's newest naming (the demo captures).
      let shown = naming.jobs.filter { !$0.dismissed }
      namingSheet = (shown.last { meetingSelection.contains($0.recording ?? "") } ?? shown.last).map { NamingSheetTarget(id: $0.id) }
      return nil
    case "voices": personSelection = "voices"; return .people
    case "person":
      if let rest { personSelection = rest; if rest.count > 0 { personTab = .overview } }
      return .people
    case "notes": return .notes
    case "note":
      if let rest { openNote(rest, fromLink: false) }
      return .notes
    // feature: notes
    case "workspace":
      if let rest { openNote(.workspace(rest), fromLink: false) }
      return .notes
    case "map":
      if let rest { mapPlace = rest }
      return .map
    // feature: memory.page
    case "memory":
      memoryPart = rest.flatMap(MemoryPart.init(rawValue:)) ?? memoryPart
      return .memory
    // feature: graphs
    case "graphs":
      if rest == "health" { memoryPart = .health; return .memory }
      if let rest, let t = GraphTab(rawValue: rest) { graphs.tab = t }
      return .graphs
    case "graph-person":
      if let rest { graphs.showPerson(rest) }
      return .graphs
    case "graph-path":
      if let rest { graphs.showIntro(to: rest) }
      return .graphs
    case "graph-pick":
      // A dot picked on the graph on screen, as a click picks it (the demo captures).
      graphs.picked[graphs.tab] = rest.map { GraphPick.node($0) }
      return .graphs
    default: return nil
    }
  }
}

struct MeetingSeek: Equatable {
  var id: String
  var t: Double
  var token = UUID()
}

extension View {
  /// suslik:// links in a section's text open in the app (`.suslikShow`), other links in the browser.
  func suslikLinks() -> some View {
    environment(\.openURL, OpenURLAction { url in
      guard let l = SuslikLink(url) else { return .systemAction }
      NotificationCenter.default.post(name: .suslikShow, object: l.showTarget)
      return .handled
    })
  }
}

/// A round picture with an emoji or initials on a colour, for rows and headers.
struct Badge: View {
  let text: String
  let color: String
  var size: CGFloat = 32
  var emoji = false
  var body: some View {
    ZStack {
      if emoji {
        Badge.tile(size).fill((Color(hex: color) ?? .gray).opacity(0.22))
        Text(text).font(.system(size: size * 0.52))
      } else {
        Circle().fill(Color(hex: color) ?? .gray)
        Text(text).font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
      }
    }
    .frame(width: size, height: size)
  }

  /// The shape of an emoji badge of [size] (a stack of them rings each in this shape: `selectionStackIcon(in:)`).
  static func tile(_ size: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.26, style: .continuous) }

  /// A stable colour for a person or voice id.
  static func color(_ id: String) -> String {
    let h = id.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
    return MeetingLook.colors[Int(h % UInt32(MeetingLook.colors.count))]
  }
}

enum When {
  /// "Mon, Nov 11 · 15:00".
  static func long(_ d: Date?) -> String {
    guard let d else { return "" }
    let sameYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
    return sameYear ? d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day().hour().minute())
      : d.formatted(.dateTime.year().month(.abbreviated).day().hour().minute())
  }

  /// "Today", "Yesterday", "Mon, Nov 11".
  static func day(_ d: Date) -> String {
    let cal = Calendar.current
    if cal.isDateInToday(d) { return String(localized: "Today") }
    if cal.isDateInYesterday(d) { return String(localized: "Yesterday") }
    let sameYear = cal.isDate(d, equalTo: Date(), toGranularity: .year)
    return sameYear ? d.formatted(.dateTime.weekday(.wide).month(.wide).day()) : d.formatted(.dateTime.year().month(.wide).day())
  }

  /// The list's short date (time today, weekday this week, else day and month).
  static func short(_ d: Date?) -> String { d.map { Dates.short($0.timeIntervalSince1970) } ?? "" }

  /// A Meetings row's time: its start as `short` says; with no start yet, the day it reached the server ("Nov 24"),
  /// never a time of day.
  static func listTime(_ r: Recording) -> String {
    guard let t = r.listTime else { return "" }
    return t.dateOnly ? t.date.formatted(.dateTime.day().month(.abbreviated)) : short(t.date)
  }

  /// A day the server writes as "2026-11-06" (a dossier's last contact, the date of a fact's source), as people write
  /// it here: "Nov 6", with the year when it is another one. Anything else is shown as it came.
  static func isoDay(_ s: String) -> String {
    let parts = s.prefix(10).split(separator: "-").compactMap { Int($0) }
    guard s.count >= 10, parts.count == 3,
          let d = Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2])) else { return s }
    let sameYear = Calendar.current.isDate(d, equalTo: Date(), toGranularity: .year)
    return sameYear ? d.formatted(.dateTime.month(.abbreviated).day()) : d.formatted(.dateTime.year().month(.abbreviated).day())
  }
}
