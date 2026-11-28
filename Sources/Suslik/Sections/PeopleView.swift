import SwiftUI
import SuslikKit
import SuslikUI

// feature: people
/// The people met, A to Z with letter headers as in Contacts, and the voices still to name.
struct PeopleList: View {
  @Bindable var sections: Sections
  @State private var search = ""
  @FocusState private var searchFocused: Bool

  var body: some View {
    let visible = sections.people.filter { $0.matches(search) }
    List(selection: $sections.personSelection) {
      if search.isEmpty, !sections.unknownVoices.isEmpty {
        Label("Voices to Name", systemImage: "person.wave.2")
          .badge(sections.unknownVoices.count)
          .tag("voices")
      }
      ForEach(PeopleBook.sections(visible), id: \.letter) { group in
        Section(group.letter) {
          ForEach(group.people) { p in
            HStack(spacing: 10) {
              Badge(text: PeopleBook.initials(p.name), color: Badge.color(p.id), size: 32)
              VStack(alignment: .leading, spacing: 1) {
                Text(p.name).lineLimit(1)
                Text(p.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
            }
            .padding(.vertical, 2)
            .tag(p.id)
          }
        }
      }
    }
    .listStyle(.sidebar)
    .overlay {
      if visible.isEmpty && (sections.unknownVoices.isEmpty || !search.isEmpty) {
        if sections.peopleFresh.problem != nil, sections.people.isEmpty {
          LoadProblemView(freshness: sections.peopleFresh, title: "Can't load people", icon: "person.2")
        } else if sections.peopleLoaded || !search.isEmpty {
          ContentUnavailableView(search.isEmpty ? "No people yet" : "Nothing found", systemImage: search.isEmpty ? "person.2" : "magnifyingglass",
                                 description: Text(search.isEmpty ? "People you meet show up here once their voices are named." : ""))
        } else {
          ProgressView()
        }
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search People")
    .searchFocused($searchFocused)
    .onReceive(NotificationCenter.default.publisher(for: .suslikSearch)) { _ in searchFocused = true }
    .task {
      Task { await sections.naming.adopt() }
      await sections.loadPeople()
      if sections.personSelection == nil { sections.personSelection = PeopleBook.sections(sections.people).first?.people.first?.id }
    }
  }
}

/// The voices Meeting Sync heard but nobody named: who they might be, Name… and Skip.
struct VoicesToName: View {
  let sections: Sections
  @State private var naming: NamingTarget?

  /// Finished namings of voices from this list (their rows are gone): what changed. Running and failed ones show in
  /// their rows. feature: meetings.voice_naming_progress
  private var finished: [NamingJob] { sections.naming.shownVoiceWide.filter { $0.isDone || $0.isLost } }

  var body: some View {
    VStack(spacing: 0) {
      if !finished.isEmpty {
        NamingBanners(sections: sections, jobs: finished).padding(.horizontal, 16).padding(.vertical, 12)
        Divider()
      }
      List {
        ForEach(sections.unknownVoices) { v in
          let change = sections.naming.job(voice: v.id)
          let working = change?.isRunning == true
          HStack(spacing: 12) {
            Badge(text: working ? PeopleBook.initials(change?.optimistic ?? "?") : "?", color: working ? Badge.color(v.id) : "#8E8E93", size: 36)
            VStack(alignment: .leading, spacing: 2) {
              // While it is being named: the new name, and Meeting Sync's step under it.
              Text(working ? change?.optimistic ?? v.label : v.label).font(.headline).lineLimit(1)
              if let change, change.isRunning || change.isFailed {
                NamingRowStatus(job: change) { sections.namingSheet = NamingSheetTarget(id: change.id) }
              } else {
                Text(subtitle(v)).font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
              }
            }
            Spacer()
            if let change, change.isFailed, change.canRetry {
              Button("Try Again") { sections.naming.retry(change.id) }
            }
            // Nothing to ask while Meeting Sync works on it: the room goes to its step (cut to "Сравниваю…" beside the
            // disabled buttons at 900 pt: Looks run 44150251012, 53-naming-voices).
            if !working {
              Button("Name…") { naming = NamingTarget(voice: v.id, label: v.label) }
              Button("Skip") { Task { try? await sections.backend.skipVoice(v.id); await sections.loadPeople(force: true) } }
            }
          }
          .padding(.vertical, 6)
        }
      }
      .overlay { if sections.unknownVoices.isEmpty { ContentUnavailableView("All voices are named", systemImage: "checkmark.circle") } }
    }
    .navigationTitle("Voices to Name")
    .sheet(item: $naming) { t in NamingSheet(sections: sections, target: t) { Task { await sections.loadPeople(force: true) } } }
    .namingProgress(sections)
    .onChange(of: sections.naming.revision) { _, _ in Task { await sections.loadPeople(force: true) } }
  }

  private func subtitle(_ v: VoiceInfo) -> String {
    var parts = [String(localized: "Heard in \(v.meetings) meetings")]
    if let s = v.suggestions.first {
      parts.append(String(localized: "Maybe \(s.name)") + (s.score.map { " · \(Int(($0 * 100).rounded()))%" } ?? ""))
    }
    return parts.joined(separator: " · ")
  }
}

// feature: people.person
/// A person: what Суслик knows (the dossier, with Not Right / Not Them), their meetings, chats and notes.
struct PersonPage: View {
  @Bindable var sections: Sections
  let id: String
  @State private var card: PersonCard?
  @State private var dossier: PersonDossier?
  @State private var meetings: [Recording]?
  @State private var chats: [Message]?
  @State private var notes: (note: NoteRow?, mentions: [NoteRow])?
  @State private var error: String?
  @State private var refreshing = false
  @State private var editing = false
  /// How fresh the page is (what this Mac kept shows first). feature: offline.cache
  private var fresh: Freshness { sections.personFresh }

  private var entry: PersonEntry? { sections.people.first { $0.id == id } }
  private var name: String { card?.name ?? dossier?.name ?? entry?.name ?? "" }
  private var pid: String { card?.registryId ?? id }

  /// Namings of their voices, or naming someone as them, while Meeting Sync works and once it is done.
  /// feature: meetings.voice_naming_progress
  private var changes: [NamingJob] { sections.naming.shown(person: id, voices: Set((card?.voices ?? []) + [pid])) }

  var body: some View {
    VStack(spacing: 0) {
      header
      if !changes.isEmpty {
        NamingBanners(sections: sections, jobs: changes)
          .padding(.horizontal, 24).padding(.bottom, 12)
          .frame(maxWidth: 808, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
      }
      Picker("", selection: $sections.personTab) { ForEach(PersonTab.allCases) { Text($0.title).tag($0) } }
        .pickerStyle(.segmented).labelsHidden().fixedSize().padding(.bottom, 10)
      Divider()
      Group {
        switch sections.personTab {
        case .overview: ScrollView { overview.padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading) }
        case .meetings: meetingsTab
        case .chats: chatsTab
        case .notes: notesTab
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .suslikLinks()
    .navigationTitle(name.isEmpty ? "Person" : name)
    .sheet(isPresented: $editing) {
      if let card { PersonEditor(sections: sections, card: card) { self.card = $0; Task { await sections.loadPeople(force: true) } } }
    }
    .task(id: id) { await load() }
    .task(id: "\(id)-\(sections.personTab.rawValue)") { await loadTab() }
    .namingProgress(sections)
    // A naming finished: their voices and meetings again (the summary stays as it is).
    .onChange(of: sections.naming.revision) { _, _ in
      Task {
        guard let c = try? await sections.backend.personCard(id) else { return }
        card = c
        if !c.recordings.isEmpty { meetings = c.recordings.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) } }
      }
    }
  }

  /// The buttons beside the name where it fits on one line with them, else under it: in a narrow column the name was
  /// broken into three lines ("Marcus / Fairwe / ather") beside a button cut to "О…" (Looks run 43961059552, 28-person
  /// at 900).
  private var header: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 14) {
        who(nameLines: 1)
        Spacer(minLength: 8)
        buttons
      }
      VStack(alignment: .leading, spacing: 10) {
        HStack(spacing: 14) { who(nameLines: 2); Spacer(minLength: 0) }
        HStack(spacing: 8) { buttons; Spacer(minLength: 0) }
      }
    }
    .controlSize(.large)
    .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
  }

  @ViewBuilder private func who(nameLines: Int) -> some View {
    Badge(text: PeopleBook.initials(name), color: Badge.color(id), size: 56)
    VStack(alignment: .leading, spacing: 3) {
      Text(name).font(.title2.weight(.semibold)).lineLimit(nameLines).textSelection(.enabled)
      // On two lines where there is little room: not cut off ("Updated 2 ho…", 28-person at 1180). Its wish for one
      // long line does not decide where the buttons go.
      Text(meta).font(.callout).foregroundStyle(.secondary).lineLimit(2).fixedSize(horizontal: false, vertical: true)
        .frame(idealWidth: 220, alignment: .leading)
    }
  }

  @ViewBuilder private var buttons: some View {
    if refreshing { ProgressView().controlSize(.small) }
    Button { Task { await refresh() } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
      .labelStyle(.iconOnly).help("Gather what Суслик knows about them again").disabled(refreshing)
    // feature: graphs
    if sections.graphs.available == true, pid.hasPrefix("p_") {
      Button { NotificationCenter.default.post(name: .suslikShow, object: "graph-person:\(pid)") } label: {
        Label("Their Network", systemImage: "point.3.connected.trianglepath.dotted")
      }
      .labelStyle(.iconOnly).help("Their network and how you know them, in Graphs")
    }
    Button { editing = true } label: { Label("Edit", systemImage: "pencil") }
      .labelStyle(.iconOnly).help(card?.registryId == nil ? "Only people in the registry can be renamed" : "Rename, aliases")
      .disabled(card?.registryId == nil)
    Button {
      Task { await sections.chatAbout(personId: pid, name: name, meetings: (meetings ?? card?.recordings ?? []).map(\.id)) }
    } label: { Label("Chat About This Person", systemImage: "bubble.left.and.text.bubble.right") }
      .buttonStyle(.borderedProminent)
  }

  private var meta: String {
    var parts: [String] = []
    if let e = entry { parts.append(e.subtitle) }
    if let u = dossier?.updatedAt {
      parts.append(String(localized: "Updated \(Date(timeIntervalSince1970: u).formatted(.relative(presentation: .named)))"))
    }
    if let n = dossier?.dossier?.sourceCount { parts.append(String(localized: "\(n) sources")) }
    if let a = card?.aliases, !a.isEmpty { parts.append(String(localized: "Also \(a.joined(separator: ", "))")) }
    return parts.joined(separator: " · ")
  }

  @ViewBuilder private var overview: some View {
    VStack(alignment: .leading, spacing: 20) {
      if let p = dossier {
        if let d = p.dossier {
          if !d.summary.isEmpty { Text(d.summary).font(.title3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
          if let lc = d.lastContact {
            InspectorSection("Last contact") {
              Label { Text("\(lc.about) · \(When.isoDay(lc.date))") } icon: { Image(systemName: lc.kind == "meeting" ? "waveform" : "bubble.left") }
            }
          }
          if !d.threads.isEmpty {
            InspectorSection("Open threads") {
              ForEach(d.threads, id: \.self) { t in
                fact(t, p) {
                  Label { Text(t.text) } icon: {
                    Image(systemName: t.who == "them" ? "arrow.down.left" : "arrow.up.right").foregroundStyle(Color.accentColor)
                  }
                  .help(t.who == "them" ? "They owe you" : "You owe them")
                }
              }
            }
          }
          if !d.facts.isEmpty {
            InspectorSection("Facts") {
              ForEach(d.facts, id: \.self) { f in
                fact(f, p) {
                  VStack(alignment: .leading, spacing: 2) {
                    Text(f.text).fixedSize(horizontal: false, vertical: true)
                    let cited = f.sources.compactMap { p.source($0).map { s in [s.title, s.date.map(When.isoDay)].compactMap { $0 }.joined(separator: ", ") } }
                    if !cited.isEmpty { Text(cited.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary) }
                  }
                }
              }
            }
          }
          if !d.topics.isEmpty {
            InspectorSection("Topics") {
              FlowRow(spacing: 6) {
                ForEach(d.topics, id: \.self) { t in
                  Text(t.text).font(.callout).padding(.horizontal, 10).padding(.vertical, 4)
                    .background(Capsule().fill(Color.accentColor.opacity(0.12)))
                    .contextMenu { Button("Not Right") { reject(t.text) } }
                }
              }
            }
          }
        } else {
          Label(p.status == "building" ? "Putting together what Суслик knows…" : "Nothing on this person yet.",
                systemImage: p.status == "building" ? "hourglass" : "person.crop.circle.badge.questionmark")
            .foregroundStyle(.secondary)
        }
        if !p.contacts.isEmpty {
          InspectorSection("Contacts") {
            ForEach(p.contacts, id: \.self) { c in
              HStack(spacing: 8) {
                Image(systemName: c.kind == "email" ? "envelope" : c.kind == "phone" ? "phone" : "paperplane").foregroundStyle(Color.accentColor).frame(width: 18)
                if let url = contactURL(c) { Link(c.value, destination: url) } else { Text(c.value).textSelection(.enabled) }
                if let l = c.label { Text(l).font(.caption).foregroundStyle(.secondary) }
              }
              .contextMenu {
                Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(c.value, forType: .string) }
                Button("Not Them") { exclude(c) }
              }
            }
          }
        }
        Text("Right-click a fact that is wrong to remove it.").font(.caption).foregroundStyle(.tertiary)
      } else if fresh.problem != nil {
        LoadProblemView(freshness: fresh, title: "Can't show this person", icon: "person.crop.circle.badge.exclamationmark")
      } else if let error {
        ContentUnavailableView("Can't show this person", systemImage: "person.crop.circle.badge.exclamationmark", description: Text(error))
      } else {
        // Meetings, Chats and Notes tabs work meanwhile; the summary comes when the server has gathered the sources.
        VStack(spacing: 8) {
          ProgressView().controlSize(.small)
          Text("Gathering what your meetings, chats, mail and notes say about them…").font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity).padding(.top, 24)
      }
    }
  }

  private func fact<V: View>(_ item: PersonDossier.Item, _ p: PersonDossier, @ViewBuilder _ content: () -> V) -> some View {
    content().contextMenu {
      Button("Not Right") { reject(item.text) }
      Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.text, forType: .string) }
    }
  }

  private var meetingsTab: some View {
    List {
      ForEach(meetings ?? []) { r in
        Button { NotificationCenter.default.post(name: .suslikShow, object: "meeting:\(r.id)") } label: {
          MeetingRow(recording: r, summary: sections.summaries[r.id]).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .overlay {
      if meetings == nil { ProgressView() } else if meetings?.isEmpty == true { ContentUnavailableView("No recordings with them yet", systemImage: "waveform") }
    }
  }

  private var chatsTab: some View {
    List {
      ForEach(chats ?? [], id: \.self) { m in
        Button { NotificationCenter.default.post(name: .suslikShow, object: "chat:\(m.chatId):\(m.id)") } label: {
          VStack(alignment: .leading, spacing: 3) {
            HStack {
              if let c = sections.store.chat(m.chatId) { AvatarView(avatar: c.avatar, title: c.displayTitle, size: 18) }
              Text(sections.store.chat(m.chatId)?.displayTitle ?? "Chat").font(.subheadline.weight(.semibold)).lineLimit(1)
              Spacer()
              Text(Dates.short(m.date)).font(.caption).foregroundStyle(.secondary)
            }
            Text((m.fromBot ? "" : "You: ") + Markdown.preview(m.text, limit: 240)).font(.callout).foregroundStyle(.secondary).lineLimit(3)
          }
          .padding(.vertical, 3).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
      }
    }
    .overlay {
      if chats == nil { ProgressView() } else if chats?.isEmpty == true { ContentUnavailableView("Not mentioned in your chats", systemImage: "bubble.left.and.bubble.right") }
    }
  }

  private var notesTab: some View {
    List {
      if let own = notes?.note {
        Section("Their note") { noteButton(own) }
      }
      if let m = notes?.mentions, !m.isEmpty {
        Section("Linked from") { ForEach(m) { noteButton($0) } }
      }
    }
    .overlay {
      if notes == nil { ProgressView() } else if notes?.note == nil && notes?.mentions.isEmpty == true {
        ContentUnavailableView("No notes about them", systemImage: "note.text")
      }
    }
  }

  private func noteButton(_ n: NoteRow) -> some View {
    Button { NotificationCenter.default.post(name: .suslikShow, object: "note:\(n.path)") } label: { NoteRowView(note: n).contentShape(Rectangle()) }
      .buttonStyle(.plain)
  }

  private func contactURL(_ c: PersonDossier.Contact) -> URL? {
    switch c.kind {
    case "email": return URL(string: "mailto:\(c.value)")
    case "phone": return URL(string: "tel:\(c.value.filter { $0.isNumber || $0 == "+" })")
    case "telegram":
      let v = c.value.hasPrefix("@") ? String(c.value.dropFirst()) : c.value
      return v.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" } ? URL(string: "https://t.me/\(v)") : nil
    default: return nil
    }
  }

  private func load() async {
    card = nil; dossier = nil; meetings = nil; chats = nil; notes = nil; error = nil
    fresh.reset()
    // The list meanwhile, not first: the page does not wait for everyone.
    Task { await sections.loadPeople() }
    // Their card and summary as this Mac kept them, at once; then the server's. feature: offline.cache
    let backend = sections.backend, id = id
    await fresh.load({
      // A refusal of either is no dead end (the summary is asked again below); no network is.
      let c = try await CacheRead.unlessUnreachable { try await backend.personCard(id) }
      return (c, try await CacheRead.unlessUnreachable { try await backend.dossier(pid: c?.registryId ?? id, refresh: false) })
    }) { (c: PersonCard?, d: PersonDossier?) in
      if let c {
        card = c
        if !c.recordings.isEmpty { meetings = c.recordings.sorted { ($0.start ?? .distantPast) > ($1.start ?? .distantPast) } }
      }
      if let d { dossier = d }
    }
    // Still being written: asked again while the server is there.
    if fresh.state == .fresh, dossier?.status == "building" || dossier == nil { await loadDossier(refresh: false) }
  }

  /// The dossier, asked again while the gateway is still writing it (every 4 s, as the phone does).
  private func loadDossier(refresh: Bool) async {
    for attempt in 0..<30 {
      do {
        let d = try await sections.backend.dossier(pid: pid, refresh: refresh && attempt == 0)
        dossier = d
        guard d.status == "building" else { return }
      } catch {
        // A slow or restarting server is not a dead end (owner, 2026-11-16: "The request timed out" and the page
        // stayed empty): keep asking; the error shows only after the last try, beside what is already on the page.
        if attempt == 29, dossier == nil { self.error = Sections.message(error) }
      }
      try? await Task.sleep(nanoseconds: 4_000_000_000)
    }
  }

  private func refresh() async {
    refreshing = true
    await loadDossier(refresh: true)
    refreshing = false
  }

  private func loadTab() async {
    switch sections.personTab {
    case .meetings where meetings == nil:
      meetings = (try? await sections.backend.recordings(person: id)) ?? []
    case .chats where chats == nil:
      let names = PeopleBook.searchNames(name, aliases: card?.aliases ?? [])
      var seen = Set<String>()
      var out: [Message] = []
      for n in names {
        for m in (try? await sections.backend.searchMessages(n, limit: 30)) ?? [] where seen.insert("\(m.chatId):\(m.id)").inserted { out.append(m) }
      }
      chats = Array(out.sorted { $0.date > $1.date }.prefix(40))
    case .notes where notes == nil:
      notes = (try? await sections.backend.personNotes(card?.registryId, name: name)) ?? (nil, [])
    default: break
    }
  }

  private func reject(_ text: String) {
    guard var d = dossier, var body = d.dossier else { return }
    body.facts.removeAll { $0.text == text }
    body.topics.removeAll { $0.text == text }
    body.threads.removeAll { $0.text == text }
    d.dossier = body
    dossier = d
    Task { do { try await sections.backend.rejectFact(pid: pid, text: text) } catch { NSSound.beep() } }
  }

  private func exclude(_ c: PersonDossier.Contact) {
    dossier?.contacts.removeAll { $0 == c }
    Task { do { try await sections.backend.excludeContact(pid: pid, kind: c.kind, value: c.value) } catch { NSSound.beep() } }
  }
}

/// Rename a person and edit the other names they go by.
struct PersonEditor: View {
  let sections: Sections
  let card: PersonCard
  let saved: (PersonCard) -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var name = ""
  @State private var aliases: [String] = []
  @State private var newAlias = ""
  @State private var error: String?
  @State private var busy = false

  var body: some View {
    Form {
      Section("Name") { TextField("Name", text: $name) }
      Section("Also known as") {
        ForEach(aliases, id: \.self) { a in
          HStack {
            Text(a)
            Spacer()
            Button { alias(a, remove: true) } label: { Image(systemName: "minus.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary)
          }
        }
        HStack {
          TextField("Add a name", text: $newAlias).onSubmit { alias(newAlias, remove: false) }
          Button("Add") { alias(newAlias, remove: false) }.disabled(newAlias.trimmingCharacters(in: .whitespaces).isEmpty)
        }
      }
      if let error { Text(error).foregroundStyle(.red) }
    }
    .formStyle(.grouped)
    .frame(width: 380, height: 360)
    .disabled(busy)
    .toolbar {
      ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
      ToolbarItem(placement: .confirmationAction) { Button("Save") { save() }.disabled(name.trimmingCharacters(in: .whitespaces).isEmpty) }
    }
    .onAppear { name = card.name; aliases = card.aliases }
  }

  private func alias(_ text: String, remove: Bool) {
    let t = text.trimmingCharacters(in: .whitespaces)
    guard !t.isEmpty, let id = card.registryId else { return }
    Task {
      busy = true
      do { let c = try await sections.backend.setAlias(id, t, remove: remove); aliases = c.aliases; newAlias = ""; saved(c) }
      catch { self.error = Sections.message(error) }
      busy = false
    }
  }

  private func save() {
    let t = name.trimmingCharacters(in: .whitespaces)
    guard let id = card.registryId else { return }
    guard t != card.name else { dismiss(); return }
    Task {
      busy = true
      do { saved(try await sections.backend.renamePerson(id, name: t)); dismiss() } catch { self.error = Sections.message(error) }
      busy = false
    }
  }
}
