import SwiftUI
import SuslikKit
import SuslikUI

/// A person a row, a link (suslik://person/<id>) or a graph opened: their id (a voice or a registry id), and what the
/// list already knew of them so the page has a name at once.
struct PersonRoute: Hashable {
  let id: String
  var name = ""
  var entry: PersonEntry?

  /// The captures' person page: the demo's person with a summary, facts and contacts.
  static let demo = PersonRoute(id: "v_marcus", name: "Marcus Fairweather")
}

// feature: people
// iOS only: People on the iPhone, an iOS list A to Z with letter headers as in Contacts (the Mac's PeopleList is a
// sidebar column beside the page). The data, the order and the search are SuslikKit's, the same as the Mac's.
struct PeopleScreen: View {
  let store: Store
  @State private var people: [PersonEntry]?
  /// The voices nobody named yet (Voices to Name), above the people.
  @State private var voices: [VoiceInfo] = []
  @State private var problem: String?
  @State private var search = ""
  /// The captures' Voices to Name (`-screen voices`, `voices-naming`): opened once the voices are in.
  @State private var showVoices = false
  /// The captures open Voices to Name once, not again on coming back.
  @State private var opened = false
  /// How fresh the list is: what this iPhone kept shows at once, then the server's (feature: cache.offline).
  @State private var fresh = Freshness()

  var body: some View {
    let visible = (people ?? []).filter { $0.matches(search) }
    List {
      // feature: people.voices.to_name
      if search.isEmpty, !voices.isEmpty {
        Section {
          NavigationLink { VoicesScreen(store: store, voices: voices) } label: {
            Label("Voices to Name", systemImage: "person.wave.2").badge(voices.count)
          }
          .accessibilityIdentifier("people.voices")
        }
      }
      ForEach(PeopleBook.sections(visible), id: \.letter) { group in
        Section(group.letter) {
          ForEach(group.people) { p in
            NavigationLink(value: PersonRoute(id: p.id, name: p.name, entry: p)) {
              HStack(spacing: 12) {
                Badge(text: PeopleBook.initials(p.name), color: Badge.color(p.id), size: 40)
                VStack(alignment: .leading, spacing: 2) {
                  Text(p.name).lineLimit(1)
                  Text(p.subtitle).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
                }
              }
              .padding(.vertical, 2)
            }
          }
        }
      }
    }
    .listStyle(.plain)
    .overlay {
      if people == nil, fresh.problem != nil {
        // feature: cache.offline
        LoadProblemView(freshness: fresh, title: "Can't load people", icon: "person.2")
      } else if let problem, people == nil {
        ContentUnavailableView("Can't Load People", systemImage: "person.2", description: Text(problem))
      } else if people == nil {
        ProgressView()
      } else if visible.isEmpty {
        if search.isEmpty {
          ContentUnavailableView("No People Yet", systemImage: "person.2", description: Text("People you meet show up here once their voices are named."))
        } else {
          ContentUnavailableView.search(text: search)
        }
      }
    }
    // feature: cache.offline
    .freshness([fresh])
    .searchable(text: $search, prompt: "Search People")
    .navigationTitle("People")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await load() }
    .task {
      // Each time it shows: back from a person renamed on their page, the list has the new name.
      await load()
      if !opened, let screen = PhoneLaunch.current.screen, screen.hasPrefix("voices"), store.backend is DemoBackend, !voices.isEmpty {
        opened = true; showVoices = true
      }
    }
    .navigationDestination(isPresented: $showVoices) {
      VoicesScreen(store: store, voices: voices, pick: PhoneLaunch.current.screen == "voices-naming" ? voices.first?.id : nil)
    }
  }

  private func load() async {
    await Self.load(fresh, backend: store.backend) { named, unknown in people = named; voices = unknown }
    problem = nil
  }

  // feature: cache.offline
  /// The people and the voices nobody named yet, as the Mac's list loads them: what this iPhone kept at once, then the
  /// server's; with the server away, the kept ones and "Offline · updated …" (the freshness says so).
  static func load(_ fresh: Freshness, backend: Backend, show: @escaping ([PersonEntry], [VoiceInfo]) -> Void) async {
    fresh.keeps = backend.keepsAnswers
    await fresh.load({
      async let named = backend.people()
      async let unknown = backend.unknownVoices()
      return (try await named, (try? await unknown) ?? [])
    }) { (named: [PersonEntry], unknown: [VoiceInfo]) in show(named, unknown) }
  }
}

// feature: people.voices.to_name
// iOS only: Voices to Name as a page of its own in People's stack (the Mac shows it beside its People list); the list
// itself, its sample, picker and progress are the shared VoicesToName.
struct VoicesScreen: View {
  let store: Store
  @State var voices: [VoiceInfo]
  /// A voice whose picker opens at once (the captures).
  var pick: String?
  @Environment(PhoneNaming.self) private var naming
  @State private var person: PersonRoute?

  var body: some View {
    @Bindable var naming = naming
    VoicesToName(voices: voices, naming: naming.activity, backend: store.backend, sheet: $naming.sheet,
                 open: { t in if t.hasPrefix("person:") { person = PersonRoute(id: String(t.dropFirst(7))) } },
                 reload: { if let v = try? await store.backend.unknownVoices() { voices = v } }, pick: pick)
      .navigationBarTitleDisplayMode(.inline)
      .navigationDestination(item: $person) { PersonScreen(store: store, route: $0) }
      .refreshable { if let v = try? await store.backend.unknownVoices() { voices = v } }
      .task { await naming.activity.adopt() }
  }
}

// feature: people.person, people.rename
// iOS only: a person on the iPhone, one scrolling iOS list with the tabs as a segmented control (the Mac's PersonPage
// has its tabs over panes in its window, a toolbar and right-click menus). The summary, its words and the loading are
// SuslikKit's and SuslikUI's, the same as the Mac's; a meeting opens MeetingScreen, a note NoteScreen, a chat Chats.
struct PersonScreen: View {
  let store: Store
  let route: PersonRoute
  @State private var tab = PersonTab.overview
  @State private var card: PersonCard?
  @State private var dossier: PersonDossier?
  @State private var meetings: [Recording]?
  @State private var summaries: [String: String] = [:]
  @State private var chats: [Message]?
  @State private var notes: (note: NoteRow?, mentions: [NoteRow])?
  @State private var problem: String?
  @State private var gathering = true
  @State private var starting = false
  @State private var chatProblem: String?
  @State private var editing = false
  @Environment(PhoneNaming.self) private var naming
  /// Their voice: what it is built from and its fixes (the shared PersonVoiceSection). feature: people.voices.samples
  @State private var voice: PersonVoiceModel?
  /// The progress sheet of a change to their voice (this page's own: the meeting page under it has its own).
  @State private var steps: NamingSheetTarget?
  /// A sample's meeting, or the voice that remains after "Same Voice As…".
  @State private var meeting: MeetingRoute?
  @State private var other: PersonRoute?

  private var name: String { card?.name ?? (route.name.isEmpty ? dossier?.name ?? "" : route.name) }
  private var pid: String { card?.registryId ?? route.id }
  /// Their voice in Meeting Sync: the card's, or the page's own id when it is a voice.
  private var voiceId: String? { card?.voices.first ?? (route.id.hasPrefix("p_") ? nil : route.id) }

  /// Changes to their voice while Meeting Sync works and once it is done. feature: meetings.voice_naming_progress
  private var changes: [NamingJob] { naming.activity.shown(person: route.id, voices: Set((card?.voices ?? []) + [pid])) }

  var body: some View {
    List {
      Section { header }
      if !changes.isEmpty {
        Section {
          NamingBanners(naming: naming.activity, jobs: changes) { steps = NamingSheetTarget(id: $0) }
        }
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
      }
      Section {
        Picker("Show", selection: $tab) { ForEach(PersonTab.allCases) { Text($0.title).tag($0) } }
          .pickerStyle(.segmented).labelsHidden()
      }
      .listRowBackground(Color.clear)
      .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
      switch tab {
      case .overview: overview
      case .meetings: meetingsTab
      case .chats: chatsTab
      case .notes: notesTab
      }
    }
    .listSectionSpacing(.compact)
    // The captures' "person-voice": the page at its end, their voice (feature: people.voices.samples).
    .defaultScrollAnchor(PhoneLaunch.current.screen == "person-voice" ? .bottom : nil)
    .navigationTitle(name)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button { Task { await loadDossier(refresh: true) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
          .disabled(gathering)
      }
      // Only a person in the registry has a name and aliases of their own to change (a voice alone has neither).
      if card?.registryId != nil {
        ToolbarItem(placement: .primaryAction) {
          Button { editing = true } label: { Label("Edit", systemImage: "pencil") }
        }
      }
    }
    .sheet(isPresented: $editing) {
      if let card { PersonEditor(backend: store.backend, card: card) { self.card = $0 } }
    }
    .alert("Can't Start the Chat", isPresented: Binding(get: { chatProblem != nil }, set: { if !$0 { chatProblem = nil } })) {
      Button("OK") { chatProblem = nil }
    } message: { Text(chatProblem ?? "") }
    .task(id: route.id) { await load() }
    .task(id: tab) { await loadTab() }
    .task(id: voiceId) { await loadVoice() }
    .personVoiceSheets(voice, name: name)
    .namingProgress(naming.activity, sheet: $steps) { open($0) }
    .navigationDestination(item: $meeting) { MeetingLoader(store: store, route: $0) }
    .navigationDestination(item: $other) { PersonScreen(store: store, route: $0) }
  }

  private var header: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack(spacing: 14) {
        Badge(text: PeopleBook.initials(name), color: Badge.color(route.id), size: 56)
        VStack(alignment: .leading, spacing: 3) {
          Text(name).font(.title2.weight(.semibold)).lineLimit(2).fixedSize(horizontal: false, vertical: true)
          // Their other names on a line of their own: wrapped into the meta line, a "·" began the second line on the SE.
          let meta = PeopleBook.meta(entry: route.entry, dossier: dossier, aliases: [])
          if !meta.isEmpty { Text(meta).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
          if let a = card?.aliases, !a.isEmpty {
            Text("Also \(a.joined(separator: ", "))").font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      Button { chatAbout() } label: {
        Label(starting ? "Starting the Chat…" : "Chat About This Person", systemImage: "bubble.left.and.text.bubble.right")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.borderedProminent).controlSize(.large)
      .disabled(starting)
    }
    .padding(.vertical, 6)
  }

  // MARK: overview

  @ViewBuilder private var overview: some View {
    if let p = dossier {
      if let d = p.dossier {
        if !d.summary.isEmpty { Section { Text(d.summary).fixedSize(horizontal: false, vertical: true) } }
        if let lc = d.lastContact {
          Section("Last Contact") {
            Label { Text("\(lc.about) · \(When.isoDay(lc.date))") } icon: { Image(systemName: lc.kind == "meeting" ? "waveform" : "bubble.left") }
          }
        }
        if !d.threads.isEmpty {
          Section("Open Threads") {
            ForEach(d.threads, id: \.self) { t in
              Label {
                VStack(alignment: .leading, spacing: 2) {
                  Text(t.text).fixedSize(horizontal: false, vertical: true)
                  Text(t.who == "them" ? "They owe you" : "You owe them").font(.caption).foregroundStyle(.secondary)
                }
              } icon: { Image(systemName: t.who == "them" ? "arrow.down.left" : "arrow.up.right").foregroundStyle(Color.accentColor) }
              .contextMenu { factMenu(t.text) }
            }
          }
        }
        if !d.facts.isEmpty {
          Section {
            ForEach(d.facts, id: \.self) { f in
              VStack(alignment: .leading, spacing: 2) {
                Text(f.text).fixedSize(horizontal: false, vertical: true)
                let cited = p.citation(f)
                if !cited.isEmpty { Text(cited).font(.caption).foregroundStyle(.secondary) }
              }
              .contextMenu { factMenu(f.text) }
            }
          } header: { Text("Facts") } footer: { Text("Touch and hold a fact that is wrong to remove it.") }
        }
        if !d.topics.isEmpty {
          Section("Topics") {
            FlowRow(spacing: 6) {
              ForEach(d.topics, id: \.self) { t in
                Text(t.text).font(.subheadline).padding(.horizontal, 10).padding(.vertical, 4)
                  .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                  .contextMenu { Button("Not Right", systemImage: "xmark.circle") { reject(t.text) } }
              }
            }
            .padding(.vertical, 4)
          }
        }
      } else {
        Section {
          Label(p.status == "building" ? "Putting together what Suslik knows…" : "Nothing on this person yet.",
                systemImage: p.status == "building" ? "hourglass" : "person.crop.circle.badge.questionmark")
            .foregroundStyle(.secondary)
        }
      }
      if !p.contacts.isEmpty {
        Section("Contacts") {
          ForEach(p.contacts, id: \.self) { c in
            HStack(spacing: 10) {
              Image(systemName: c.symbol).foregroundStyle(Color.accentColor).frame(width: 22)
              if let url = c.url { Link(c.value, destination: url) } else { Text(c.value).textSelection(.enabled) }
              Spacer(minLength: 4)
              if let l = c.label { Text(l).font(.caption).foregroundStyle(.secondary) }
            }
            .contextMenu {
              Button("Copy", systemImage: "doc.on.doc") { Platform.copy(c.value) }
              Button("Not Them", systemImage: "person.crop.circle.badge.xmark", role: .destructive) { exclude(c) }
            }
          }
        }
      }
    } else if let problem {
      Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(.secondary) }
    } else {
      // Meetings, Chats and Notes work meanwhile; the summary comes when the server has gathered the sources.
      Section {
        HStack(spacing: 10) {
          ProgressView()
          Text("Gathering what your meetings, chats, mail and notes say about them…").font(.subheadline).foregroundStyle(.secondary)
        }
      }
    }
    // feature: people.voices.samples
    if let voice { PersonVoiceSection(model: voice, name: name, registered: card?.registryId != nil) }
  }

  @ViewBuilder private func factMenu(_ text: String) -> some View {
    Button("Copy", systemImage: "doc.on.doc") { Platform.copy(text) }
    Button("Not Right", systemImage: "xmark.circle", role: .destructive) { reject(text) }
  }

  // MARK: the other tabs

  @ViewBuilder private var meetingsTab: some View {
    if let meetings {
      if meetings.isEmpty {
        Section { empty("No recordings with them yet", "waveform") }
      } else {
        Section {
          ForEach(meetings) { r in
            NavigationLink { MeetingScreen(store: store, recording: r) } label: { MeetingRow(recording: r, summary: summaries[r.id]) }
              .task { await summary(r) }
          }
        }
      }
    } else {
      Section { ProgressView().frame(maxWidth: .infinity) }
    }
  }

  @ViewBuilder private var chatsTab: some View {
    if let chats {
      if chats.isEmpty {
        Section { empty("Not mentioned in your chats", "bubble.left.and.bubble.right") }
      } else {
        Section {
          ForEach(chats, id: \.self) { m in
            Button { Platform.open(URL(string: "suslik://chat/\(m.chatId)?message=\(m.id)")!) } label: { chatRow(m) }
              .buttonStyle(.plain)
          }
        }
      }
    } else {
      Section { ProgressView().frame(maxWidth: .infinity) }
    }
  }

  private func chatRow(_ m: Message) -> some View {
    let chat = store.chat(m.chatId)
    return VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 6) {
        if let chat { AvatarView(avatar: chat.avatar, title: chat.displayTitle, size: 20) }
        Text(chat?.displayTitle ?? String(localized: "Chat")).font(.subheadline.weight(.semibold)).lineLimit(1)
        Spacer(minLength: 4)
        Text(Dates.short(m.date)).font(.caption).foregroundStyle(.secondary)
      }
      Text((m.fromBot ? "" : String(localized: "You: ")) + Markdown.preview(m.text, limit: 240))
        .font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }

  @ViewBuilder private var notesTab: some View {
    if let notes {
      if let own = notes.note {
        Section("Their Note") { NavigationLink(value: NoteTarget.vault(own.path)) { NoteResultRow(note: own) } }
      }
      if !notes.mentions.isEmpty {
        Section("Linked From") {
          ForEach(notes.mentions) { n in NavigationLink(value: NoteTarget.vault(n.path)) { NoteResultRow(note: n) } }
        }
      }
      if notes.note == nil, notes.mentions.isEmpty { Section { empty("No notes about them", "doc.text") } }
    } else {
      Section { ProgressView().frame(maxWidth: .infinity) }
    }
  }

  private func empty(_ title: LocalizedStringKey, _ icon: String) -> some View {
    Label(title, systemImage: icon).foregroundStyle(.secondary)
  }

  // MARK: loading

  private func load() async {
    card = try? await store.backend.personCard(route.id)
    if let c = card, !c.recordings.isEmpty { meetings = PeopleBook.newestFirst(c.recordings) }
    await loadDossier(refresh: false)
  }

  /// Their voice (its samples), followed through the iPhone's naming activity and this page's progress sheet.
  private func loadVoice() async {
    guard let v = voiceId else { voice = nil; return }
    let m = PersonVoiceModel(voice: v, naming: naming.activity, backend: store.backend,
                             open: { open($0) }, showSteps: { steps = NamingSheetTarget(id: $0) })
    voice = m
    await m.load()
  }

  /// A sample's meeting, or a voice's page (after Same Voice As…, or from the progress sheet).
  private func open(_ target: String) {
    let p = target.split(separator: ":").map(String.init)
    guard p.count > 1 else { return }
    switch p[0] {
    case "meeting": meeting = MeetingRoute(id: p[1])
    case "person": other = PersonRoute(id: p[1])
    default: break
    }
  }

  /// The dossier, asked again while the gateway is still writing it (every 4 s, as the Mac and Android do).
  private func loadDossier(refresh: Bool) async {
    gathering = true
    defer { gathering = false }
    for attempt in 0..<30 {
      do {
        let d = try await store.backend.dossier(pid: pid, refresh: refresh && attempt == 0)
        dossier = d; problem = nil
        guard d.status == "building" else { return }
      } catch {
        // A slow or restarting server is no dead end: the problem shows only after the last try.
        if attempt == 29, dossier == nil { problem = PlainReason.of(error) }
      }
      try? await Task.sleep(for: .seconds(4))
      if Task.isCancelled { return }
    }
  }

  private func loadTab() async {
    switch tab {
    case .meetings where meetings == nil:
      meetings = PeopleBook.newestFirst((try? await store.backend.recordings(person: route.id)) ?? [])
    case .chats where chats == nil:
      chats = await store.backend.personChats(name: name, aliases: card?.aliases ?? [])
    case .notes where notes == nil:
      notes = (try? await store.backend.personNotes(card?.registryId, name: name)) ?? (nil, [])
    default: break
    }
  }

  /// A meeting row's second line: its summary's description, fetched once.
  private func summary(_ r: Recording) async {
    guard r.done, summaries[r.id] == nil else { return }
    summaries[r.id] = ""
    if let d = try? await store.backend.recording(r.id) { summaries[r.id] = d.description.isEmpty ? d.keyPoints.first ?? "" : d.description }
  }

  private func chatAbout() {
    starting = true
    Task {
      defer { starting = false }
      do {
        let ids = (meetings ?? card?.recordings ?? []).map(\.id)
        if let id = try await store.chatAbout(personId: pid, meetings: ids) { Platform.open(URL(string: "suslik://chat/\(id)")!) }
      } catch { chatProblem = PlainReason.of(error) }
    }
  }

  // feature: people.dossier_feedback
  private func reject(_ text: String) {
    guard var d = dossier, var body = d.dossier else { return }
    body.facts.removeAll { $0.text == text }
    body.topics.removeAll { $0.text == text }
    body.threads.removeAll { $0.text == text }
    d.dossier = body
    dossier = d
    Task { try? await store.backend.rejectFact(pid: pid, text: text) }
  }

  private func exclude(_ c: PersonDossier.Contact) {
    dossier?.contacts.removeAll { $0 == c }
    Task { try? await store.backend.excludeContact(pid: pid, kind: c.kind, value: c.value) }
  }
}
