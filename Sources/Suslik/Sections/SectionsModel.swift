import AppKit
import SwiftUI
import SuslikKit
import SuslikUI

/// The sections beside the chats, as sidebar places (Mail's layout: the place, its list, the item).
enum SectionPlace: String, CaseIterable, Hashable {
  case inbox, asks, meetings, people, graphs, memory, notes, map

  var title: String {
    switch self {
    case .inbox: String(localized: "Inbox")
    case .asks: String(localized: "Asks")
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
    case .asks: "questionmark.bubble"
    case .meetings: "waveform"
    case .people: "person.2"
    case .graphs: "point.3.connected.trianglepath.dotted"
    case .memory: "brain"
    case .notes: "note.text"
    case .map: "map"
    }
  }
}

/// The Asks section's two parts.
enum AsksPart: Hashable { case asks, circles(CirclesRoute), askedByMe, peers(PeersRoute) }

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
  /// The meeting speaker whose "Who is this?" picker is open. feature: meetings.speaker_change
  var speakerChange: SpeakerChangeTarget?
  /// The Graphs section (owner only). feature: graphs
  let graphs: GraphsModel
  /// Recordings this Mac is sending to Meeting Sync, above the meetings. feature: meetings.upload
  let uploads: MeetingUploads
  /// The Memory page's part picked in its list (the page scrolls to it). feature: memory.page
  var memoryPart: MemoryPart? {
    didSet { if case .contours = memoryPart {} else if !contourBack.isEmpty { contourBack = [] } }
  }
  /// The Asks section's part on screen, and the Circles screens he came through (feature: asks.list, circles.edit).
  var asksPart: AsksPart = .asks
  var circlesBack: [CirclesRoute] = []
  /// Connected Susliks' pages opened before this one (Back). feature: peers.pair
  var peersBack: [PeersRoute] = []
  /// The Contours screens he came through to the one shown, for Back (feature: contours.review).
  var contourBack: [ContourRoute] = []

  /// A Contours screen opened from another: Back returns to it.
  func open(_ p: MemoryPart) {
    if case .contours(let from)? = memoryPart, case .contours(let to) = p, from != to { contourBack.append(from) }
    memoryPart = p
  }

  /// A part picked in the list: it starts afresh, with nothing to go back to.
  func pick(_ p: MemoryPart) {
    contourBack = []
    memoryPart = p
  }

  /// Back to the Contours screen before; with none, the page.
  func contourGoBack() {
    let to = contourBack.popLast() ?? .page
    memoryPart = .contours(to)
  }

  /// A naming as the naming sheet starts it: shown at once, and its progress sheet over the page once the naming
  /// sheet has gone (as the phone opens its progress sheet after a pick).
  func startNaming(_ request: NamingRequest, label: String, optimistic: String) {
    let id = naming.start(request, label: label, optimistic: optimistic)
    Task {
      try? await Task.sleep(nanoseconds: 450_000_000)
      if naming.job(id) != nil { namingSheet = NamingSheetTarget(id: id) }
    }
  }

  /// Where an Inbox answer opens its chat (feature: deeplinks).
  @ObservationIgnored let requests: ShowRequests

  init(store: Store, requests: ShowRequests = .shared) {
    self.store = store
    self.requests = requests
    // feature: offline.cache
    let inbox = InboxModel(store: store, fresh: Sections.freshness())
    inbox.refused = { NSSound.beep() }
    inboxModel = inbox
    for f in [meetingsFresh, peopleFresh, notesFresh, recordingFresh, personFresh, noteFresh] { f.keeps = store.backend.keepsAnswers }
    naming = NamingActivity(backend: store.backend, defaults: LaunchOptions.current.demo ? nil : .standard)
    graphs = GraphsModel(store: store, defaults: LaunchOptions.current.demo ? nil : .standard)
    uploads = MeetingUploads { [weak store] in store?.backend }
    store.onInbox = { [weak self] id in Task { await self?.inboxArrived(id) } }
    // A read or dismiss the server refused after waiting offline: the Inbox as the server has it. feature: offline.cache
    store.onActionRefused = { [weak self] a, _ in if a.inboxId != nil { NSSound.beep(); Task { await self?.loadInbox() } } }
    // An upload done: the meeting is in the list at once, processing, and picked.
    uploads.onFinished = { [weak self] id in
      Task {
        await self?.loadMeetings(force: true)
        if let id, self?.recording(id) != nil { self?.meetingSelection = [id] }
      }
    }
    // A naming still running when the app quit (or started on another device) shows its progress from the start.
    Task { [naming] in await naming.adopt() }
  }

  static func message(_ e: Error) -> String {
    if let g = e as? GatewayError {
      if g.status == 403 { return String(localized: "Only the owner can see this.") }
      if g.status == 501 || g.status == 503 { return String(localized: "This is not set up on the server.") }
      return g.message
    }
    return PlainReason.of(e)
  }

  // MARK: inbox

  /// The Inbox, as the iPhone holds it too (SuslikKit's InboxModel). feature: inbox
  let inboxModel: InboxModel
  var inbox: [InboxItem] {
    get { inboxModel.items }
    set { inboxModel.items = newValue }
  }
  var inboxError: String?
  // feature: offline.cache, cache.offline
  /// How fresh each list is (the one indicator; what this Mac kept shows first).
  var inboxFresh: Freshness { inboxModel.fresh }
  let meetingsFresh = Sections.freshness()
  let peopleFresh = Sections.freshness()
  let notesFresh = Sections.freshness()
  /// The page beside the list (one at a time: each page resets it when it opens).
  let recordingFresh = Sections.freshness()
  let personFresh = Sections.freshness()
  let noteFresh = Sections.freshness()

  /// What a section shows from this Mac's copies: its list, and the page open beside it.
  func freshness(for place: SectionPlace) -> [Freshness] {
    switch place {
    case .inbox: [inboxFresh]
    case .asks:
      switch asksPart {
      case .askedByMe: [store.peers.askedFresh]
      case .peers: [store.peers.peersFresh]
      default: [store.circles.asksFresh, store.circles.circlesFresh]
      }
    case .meetings: [meetingsFresh] + (meetingSelection.count == 1 ? [recordingFresh] : [])
    case .people: [peopleFresh] + (personSelection.map { $0 != "voices" } == true ? [personFresh] : [])
    case .notes: [notesFresh] + (noteTarget != nil ? [noteFresh] : [])
    case .map: [meetingsFresh]
    case .graphs: [graphs.freshness]
    // (and the memory import's, which RootView adds: the window follows that feed)
    case .memory:
      // A Contours screen: the freshness of what it shows (feature: contours.review).
      if case .contours(let r)? = memoryPart { [graphs.healthFreshness, Self.freshness(of: r, store.contours)] } else { [graphs.healthFreshness] }
    }
  }
  var inboxSelection: String?
  /// Every notification selected (⌘-click, ⇧-click, ⌘A); `inboxSelection` is the one clicked last.
  /// feature: inbox.multiselect
  var inboxChosen: Set<String> = []
  var inboxUnread: Int { inboxModel.unread }

  func loadInbox() async {
    await inboxModel.load()
    inboxError = inboxFresh.problem.map(Sections.message)
  }

  /// A problem in the section's words: the contract's for no network and no answer, the place's for a refusal.
  static func message(_ p: Freshness.Problem) -> String { Freshness.text(p) }

  /// The freshness of what a Contours screen shows.
  static func freshness(of r: ContourRoute, _ m: ContoursModel) -> Freshness {
    switch r {
    case .page, .contour: m.fresh
    case .proposal: m.proposalFresh
    case .floors: m.floorsFresh
    case .statements: m.statementsFresh
    case .review, .quote: m.itemsFresh
    }
  }

  /// A section's freshness, its refusals said in the sections' words ("Only the owner can see this.").
  static func freshness() -> Freshness {
    let f = Freshness()
    f.words = { Sections.message($0) }
    return f
  }

  /// [list] with the reads and dismissals still waiting for the server made (they show done).
  func withWaiting(_ list: [InboxItem]) -> [InboxItem] { inboxModel.withWaiting(list) }

  func inboxArrived(_ id: String) async { await inboxModel.arrived(id) }

  func markRead(_ id: String) { inboxModel.markRead(id) }

  // feature: inbox.multiselect
  /// Several notifications read at once (a selection, or Mark All as Read): shown read now, and each one the server
  /// refuses is unread again.
  func markRead(_ ids: Set<String>) async { await inboxModel.markRead(ids) }

  func markAllRead() async { await inboxModel.markAllRead() }

  func dismiss(_ ids: Set<String>) {
    // As in Mail: the selection moves to the next item.
    let first = inbox.firstIndex { ids.contains($0.id) }
    inboxModel.dismiss(ids)
    if let s = inboxSelection, ids.contains(s) {
      inboxSelection = first.flatMap { inbox.indices.contains($0) ? inbox[$0].id : inbox.last?.id }
    }
    inboxChosen = inboxSelection.map { [$0] } ?? []
  }

  /// Opens what an item leads to: its link (in the app, or the browser), or the chat it starts. Its answer comes
  /// later: if he typed or clicked in the window meanwhile, it is offered, not opened (feature: deeplinks).
  func open(_ item: InboxItem) async {
    let click = requests.click(from: store, inWindow: true)
    do {
      switch try await inboxModel.open(item) {
      case .target(let t):
        guard let click else { return }
        requests.answer(click, link: t, title: Sections.linkTitle(t, item.title), target: Sections.inAppTarget(t)) { Sections.follow(t) }
      case .chat(let id): await showChat(id, click: click)
      }
    } catch { inboxError = Sections.message(error); NSSound.beep() }
  }

  /// A chat the server just made: waits for it to be in the list, then opens it. [click]: the click that asked for it,
  /// whose answer this is (ShowRequests.answer); nil: shown in the window at once, as asked.
  func showChat(_ id: Int64, message: Int64? = nil, click: ShowRequests.Ticket? = nil) async {
    if store.chat(id) == nil { await store.refresh() }
    for _ in 0..<15 where store.chat(id) == nil { try? await Task.sleep(nanoseconds: 200_000_000) }
    let target = "chat:\(id)" + (message.map { ":\($0)" } ?? "")
    if let click { requests.answer(click, target, title: store.chat(id)?.displayTitle ?? "") }
    else { NotificationCenter.default.post(name: .suslikShow, object: target) }
  }

  func reply(_ item: InboxItem, text: String) async -> Bool {
    let click = requests.click(from: store, inWindow: true)
    do {
      let chat = try await inboxModel.reply(item, text: text)
      if let click { await showChat(chat, click: click) }
      return true
    } catch { inboxError = Sections.message(error); return false }
  }

  func act(_ item: InboxItem, _ action: InboxItem.Action) async {
    let click = requests.click(from: store, inWindow: true)
    do {
      let chat = try await inboxModel.act(item, action)
      if let click { await showChat(chat, click: click) }
    } catch { inboxError = Sections.message(error); NSSound.beep() }
  }

  /// The `.suslikShow` target of an Inbox answer's link that opens in the main window (`follow`); nil for the browser.
  static func inAppTarget(_ link: String) -> String? {
    guard let url = URL(string: link), let l = SuslikLink(url) else { return nil }
    if case .inbox = l { return nil }
    return l.showTarget
  }

  /// What a late link's notice names: the item, or the site it leads to.
  static func linkTitle(_ link: String, _ item: String) -> String {
    guard let url = URL(string: link), url.scheme == "https" || url.scheme == "http" else { return item }
    return url.host() ?? item
  }

  /// A link from anywhere: suslik:// opens in the app, anything else in the browser.
  static func follow(_ link: String) {
    guard let url = URL(string: link) else { return }
    if let l = SuslikLink(url) {
      if case .inbox = l { return }
      NotificationCenter.default.post(name: .suslikShow, object: l.showTarget)
    } else {
      Platform.open(url)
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
    let backend = backend
    await meetingsFresh.load({ try await backend.recordings() }) { [weak self] in self?.recordings = $0 }
    if meetingsFresh.hasData { meetingsLoaded = true }
    if meetingsFresh.state == .fresh { meetingsLoadedAt = Date() }
    meetingsError = meetingsFresh.problem.map(Sections.message)
  }

  func recording(_ id: String) -> Recording? { recordings.first { $0.id == id } }

  /// The naming revision the kept details are from: a finished naming relabels other meetings too.
  @ObservationIgnored private var detailsRevision = 0

  /// A processed meeting's detail, kept once fetched.
  func detail(_ id: String, reload: Bool = false) async throws -> MeetingDetail {
    if detailsRevision != naming.revision { details = [:]; detailsRevision = naming.revision }
    if !reload, let d = details[id] { return d }
    // A row's summary from what this Mac kept, without asking (the recording's page asks: reload). feature: offline.cache
    let backend = backend
    if !reload, backend.keepsAnswers, let kept = await CacheRead.only({ try await backend.recording(id) }) {
      details[id] = kept.value
      if summaries[id] == nil || summaries[id] == "" { summaries[id] = kept.value.description.isEmpty ? kept.value.keyPoints.first ?? "" : kept.value.description }
      return kept.value
    }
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
      await showChat(try await store.discuss(meetings: ids))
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
    let backend = backend
    await peopleFresh.load({
      async let named = backend.people()
      async let unknown = backend.unknownVoices()
      return (try await named, (try? await unknown) ?? [])
    }) { [weak self] (named: [PersonEntry], unknown: [VoiceInfo]) in self?.people = named; self?.unknownVoices = unknown }
    peopleLoaded = peopleFresh.hasData
    peopleError = peopleFresh.problem.map(Sections.message)
  }

  /// "Chat About This Person": a chat that has read their meetings (a plain new chat when there are none).
  func chatAbout(personId: String, name: String, meetings: [String]) async {
    do {
      guard let id = try await store.chatAbout(personId: personId, meetings: meetings) else { return }
      if meetings.isEmpty { NotificationCenter.default.post(name: .suslikShow, object: "chat:\(id)") } else { await showChat(id) }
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
  /// The vault's top folders and notes, as last loaded.
  var notesRoot: NoteListing?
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
    // feature: asks.list
    case "asks": asksPart = .asks; return .asks
    // "circles", "circles:circle:<id>", "circles:person:<id>": Circles in the Asks section (the captures)
    case "circles":
      let p = (rest ?? "").split(separator: ":", maxSplits: 1).map(String.init)
      circlesBack = []
      switch p.first {
      case "circle" where p.count == 2: circlesBack = [.home]; asksPart = .circles(.circle(p[1]))
      case "person" where p.count == 2: circlesBack = [.home]; asksPart = .circles(.person(p[1]))
      default: asksPart = .circles(.home)
      }
      return .asks
    // feature: asks.outgoing
    case "asked-by-me": asksPart = .askedByMe; return .asks
    // "connected-susliks", "connected-susliks:<fp>": Connected Susliks in the Asks section, or one Suslik's page (the
    // captures). An invite opened from a link waits in store.peers.incoming. feature: peers.pair
    case "connected-susliks":
      if let rest { peersBack = [.home]; asksPart = .peers(.peer(rest)) } else { peersBack = []; asksPart = .peers(.home) }
      return .asks
    // "demo-upload:<path>": a recording sent as a drop sends it (the demo captures). feature: meetings.upload
    case "demo-upload" where LaunchOptions.current.demo:
      if let rest { uploads.add([URL(fileURLWithPath: rest)]) }
      return .meetings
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
    case "speaker-change":
      // "speaker-change:<recording>:<speaker>": that speaker's picker over its meeting's People tab. feature: meetings.speaker_change
      let p = (rest ?? "").split(separator: ":").map(String.init)
      guard p.count == 2, let n = Int(p[1]) else { return nil }
      meetingSelection = [p[0]]
      speakerChange = SpeakerChangeTarget(recording: p[0], speaker: n)
      return .meetings
    case "share-summary" where LaunchOptions.current.demo:
      // "share-summary:<recording>": its Share sheet on the summary as text (the demo captures). feature: meetings.share_summary
      guard let rest else { return nil }
      meetingSelection = [rest]
      MeetingExportUI.shareSummary(rest, sections: self)
      return .meetings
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
      // "map:<place or meeting id>", or a link's "map:meeting:<id>" (DeepLink.showTarget): that meeting's place.
      if let rest { mapPlace = rest.hasPrefix("meeting:") ? String(rest.dropFirst("meeting:".count)) : rest }
      return .map
    // feature: memory.page
    case "memory":
      memoryPart = rest.flatMap(MemoryPart.init(rawValue:)) ?? memoryPart
      return .memory
    // feature: graphs
    case "graphs":
      if rest == "health" { memoryPart = .overview; return .memory }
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
      guard let l = SuslikLink(url) else { return DeepLinks.fallback(url) }
      NotificationCenter.default.post(name: .suslikShow, object: l.showTarget)
      return .handled
    })
  }
}
