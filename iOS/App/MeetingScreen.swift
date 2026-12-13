import SwiftUI
import SuslikKit
import SuslikUI

// feature: meetings.recording
// iOS only: one meeting on the iPhone, its tabs (Summary, Transcript, People, Notes) as a segmented control over the
// page and the player as a bar under it (the Mac's RecordingPage is a pane of its window, with a toolbar and menus).
// The transcript, the player, the speaker picker, the notes' rows and the Markdown export are the shared ones.
struct MeetingScreen: View {
  let store: Store
  let recording: Recording
  @State private var tab: RecordingTab
  @State private var detail: MeetingDetail?
  @State private var problem: String?
  @State private var player = AudioPlayer()
  /// A named speaker's page, from the transcript or People. feature: people.person
  @State private var person: PersonRoute?
  /// The speaker whose picker is open. feature: meetings.speaker_change
  @State private var changing: MeetingDetail.Speaker?
  /// Speakers Meeting Sync is relabelling, with the name picked (shown at once).
  @State private var working: [Int: String] = [:]
  @State private var failed: String?

  /// The vault's notes about this meeting (the Notes tab).
  @State private var notes: [NoteRow]?
  /// The Markdown files to share, one per choice (written when the meeting is in). feature: meetings.export
  @State private var exports: [MeetingExport.Content: URL] = [:]
  @State private var discussing = false
  @State private var notice: String?

  init(store: Store, recording: Recording, tab: RecordingTab = .summary) {
    self.store = store
    self.recording = recording
    _tab = State(initialValue: tab)
  }

  var body: some View {
    VStack(spacing: 0) {
      if recording.done {
        Picker("Show", selection: $tab) { ForEach(RecordingTab.allCases) { Text($0.title).tag($0) } }
          .pickerStyle(.segmented)
          .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
          .accessibilityIdentifier("meeting.tabs")
      }
      content.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .safeAreaInset(edge: .bottom, spacing: 0) {
      if detail?.audio != nil {
        VStack(spacing: 0) {
          Divider()
          PlayerBar(player: player)
        }
        .background(.bar)
      }
    }
    .navigationTitle(detail?.title ?? recording.displayTitle)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { toolbar }
    .navigationDestination(item: $person) { PersonScreen(store: store, route: $0) }
    .sheet(item: $changing) { s in picker(s) }
    .alert(notice ?? "", isPresented: Binding(get: { notice != nil }, set: { if !$0 { notice = nil } })) { Button("OK") { notice = nil } }
    .task(id: recording.id) {
      await load()
      await demo()
    }
    .onDisappear { player.stop() }
  }

  @ViewBuilder private var content: some View {
    if let d = detail {
      switch tab {
      case .summary: summary(d)
      case .transcript:
        // feature: meetings.transcript
        MeetingTranscript(detail: d, player: player, speaker: { tapped($0, in: d) }, change: { n in changing = d.speakers.first { $0.speaker == n } })
      case .people: people(d)
      case .notes: notesList
      }
    } else if let problem {
      ContentUnavailableView(recording.failed ? String(localized: "Processing failed") : String(localized: "Can't show this meeting"),
                             systemImage: "exclamationmark.triangle", description: Text(recording.failed ? recording.reason ?? problem : problem))
    } else if recording.done {
      ProgressView()
    } else {
      ContentUnavailableView(recording.statusText, systemImage: recording.failed ? "exclamationmark.triangle" : "hourglass",
                             description: Text(recording.failed ? "" : String(localized: "Suslik is still working on this recording.")))
    }
  }

  // MARK: summary

  private func summary(_ d: MeetingDetail) -> some View {
    List {
      Section {
        HStack(spacing: 12) {
          Badge(text: MeetingLook.emoji(d.emoji ?? recording.picture, id: recording.id),
                color: MeetingLook.color(d.emoji ?? recording.picture, id: recording.id), size: 44, emoji: true)
          VStack(alignment: .leading, spacing: 2) {
            Text(d.title.isEmpty ? recording.displayTitle : d.title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Text(meta(d)).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          }
        }
      }
      if !d.description.isEmpty { Section("Summary") { Text(d.description).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) } }
      if !d.keyPoints.isEmpty { Section("Key Points") { ForEach(d.keyPoints, id: \.self) { Text($0) } } }
      if !d.decisions.isEmpty { Section("Decisions") { ForEach(d.decisions, id: \.self) { Text($0) } } }
      if !d.actions.isEmpty {
        Section("Action Items") {
          ForEach(Array(d.actions.enumerated()), id: \.offset) { _, a in
            VStack(alignment: .leading, spacing: 2) {
              Text(a.task)
              let who = [a.owner, a.due].filter { !$0.isEmpty }.joined(separator: " · ")
              if !who.isEmpty { Text(who).font(.caption).foregroundStyle(.secondary) }
            }
          }
        }
      }
      if d.description.isEmpty && d.keyPoints.isEmpty && d.decisions.isEmpty && d.actions.isEmpty {
        Section { Text("No summary for this meeting.").foregroundStyle(.secondary) }
      }
    }
  }

  /// "Mon 8 Dec, 15:00 · 47:00 · Zoom".
  private func meta(_ d: MeetingDetail) -> String {
    var parts: [String] = []
    if let s = d.start ?? recording.start { parts.append(When.long(s)) }
    if let l = d.duration ?? recording.duration { parts.append(MeetingDetail.clock(l)) }
    if let p = d.place ?? recording.place?.label { parts.append(p) }
    return parts.joined(separator: " · ")
  }

  // MARK: people

  // feature: meetings.people
  /// Who spoke and how much, and a sample of each voice.
  private func people(_ d: MeetingDetail) -> some View {
    List {
      Section {
        ForEach(d.speakers) { s in speakerRow(d, s) }
      } footer: {
        if let failed { Text(failed).foregroundStyle(SecretsBadge.badText) }
        else if d.matching { Label("Working out who the other voices are…", systemImage: "hourglass") }
      }
    }
  }

  private func speakerRow(_ d: MeetingDetail, _ s: MeetingDetail.Speaker) -> some View {
    let busy = working[s.speaker]
    // Narrow enough for the smallest iPhone: the name keeps the room, the sample and Name…/Change… in one column on
    // every row; the transcript's guess at an unnamed voice on a line of its own.
    return HStack(spacing: 10) {
      Badge(text: s.owner && busy == nil ? String(localized: "You").prefix(1).uppercased() : PeopleBook.initials(s.unnamed && busy == nil ? "?" : busy ?? s.label),
            color: s.unnamed && busy == nil ? "#8E8E93" : Badge.color(s.voice ?? s.label), size: 34)
      VStack(alignment: .leading, spacing: 2) {
        Text(busy ?? (s.owner ? String(localized: "You") : s.label)).font(.body.weight(.semibold)).lineLimit(2)
        if busy != nil {
          Label("Updating the meeting…", systemImage: "hourglass").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        } else {
          Text(d.talkLine(s.speaker)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
          if s.unnamed, let g = s.guess {
            // With its score where it fits, else the name alone (the SE).
            ViewThatFits(in: .horizontal) {
              Text(guess(g))
              Text(guess(g, score: false))
            }
            .font(.footnote).foregroundStyle(.secondary).lineLimit(1)
          }
        }
      }
      .layoutPriority(1)
      Spacer(minLength: 4)
      if d.audio != nil {
        Button { player.sample(d, speaker: s.speaker) } label: { Image(systemName: "play.circle").font(.title2) }
          .buttonStyle(.borderless).accessibilityLabel("Play a sample of this voice")
      }
      // feature: meetings.speaker_change
      ZStack(alignment: .trailing) {
        Text("Change…").hidden()
        Text("Name…").hidden()
        Button(s.unnamed ? "Name…" : "Change…") { changing = s }
          .buttonStyle(.borderless).disabled(busy != nil)
      }
      .fixedSize()
    }
    .contentShape(Rectangle())
    .onTapGesture { tapped(s.speaker, in: d) }
  }

  /// "Likely Jan Novak · 82%".
  private func guess(_ g: MeetingDetail.Guess, score: Bool = true) -> String {
    String(localized: "Likely \(g.name)") + (score ? g.confidence.map { " · \(Int(($0 * 100).rounded()))%" } ?? "" : "")
  }

  // MARK: notes

  // feature: meetings.notes
  /// The vault's notes about this meeting; a tap opens the note.
  private var notesList: some View {
    let rows: [NoteRow] = notes ?? []
    return List {
      ForEach(rows) { n in
        Button { if let u = URL(string: SuslikLink.noteURL(n.path)) { Platform.open(u) } } label: { NoteResultRow(note: n) }
          .buttonStyle(.plain)
      }
    }
    .overlay {
      if notes == nil { ProgressView() } else if notes?.isEmpty == true {
        ContentUnavailableView("No Notes", systemImage: "note.text", description: Text("Notes in the vault about this meeting show up here."))
      }
    }
  }

  // MARK: toolbar

  @ToolbarContentBuilder private var toolbar: some ToolbarContent {
    if recording.done {
      ToolbarItem(placement: .primaryAction) {
        Menu {
          // feature: meetings.discuss
          Button { discuss() } label: { Label("Discuss in a Chat", systemImage: "bubble.left.and.text.bubble.right") }
            .disabled(discussing)
          // feature: meetings.export
          if !exports.isEmpty {
            Section("Share as a Markdown File") {
              ForEach(MeetingExport.Content.allCases) { c in
                if let url = exports[c] { ShareLink(item: url) { Label(c.title, systemImage: c == .transcript ? "text.quote" : "doc.text") } }
              }
            }
          }
          // feature: meetings.share_summary
          if let d = detail {
            ShareLink(item: MeetingExport.markdown(d, content: .summary)) { Label("Share the Summary as Text", systemImage: "text.alignleft") }
          }
        } label: {
          if discussing { ProgressView() } else { Label("More", systemImage: "ellipsis") }
        }
        .accessibilityIdentifier("meeting.more")
      }
    }
  }

  // MARK: actions

  /// A new chat that has read this meeting, opened in Chats.
  private func discuss() {
    discussing = true
    Task {
      defer { discussing = false }
      do { Platform.open(URL(string: "suslik://chat/\(try await store.discuss(meetings: [recording.id]))")!) }
      catch { notice = PlainReason.of(error) }
    }
  }

  /// A speaker's name tapped (in the transcript or People): who they are when nobody said (the picker), their page
  /// when they are someone.
  private func tapped(_ n: Int, in d: MeetingDetail) {
    guard let s = d.speakers.first(where: { $0.speaker == n }), working[n] == nil else { return }
    if !s.owner, !s.unnamed, let p = s.person { person = PersonRoute(id: p, name: s.label); return }
    changing = s
  }

  /// The speaker picker (shared with the Mac): this speaker of this meeting only. feature: meetings.speaker_change
  @ViewBuilder private func picker(_ s: MeetingDetail.Speaker) -> some View {
    if let d = detail {
      SpeakerChangePicker(speaker: s, talk: d.talkLine(s.speaker), search: { [backend = store.backend] q in (try? await backend.searchPeople(q)) ?? [] },
                          play: d.audio == nil ? nil : { player.sample(d, speaker: s.speaker) }, playing: player.playing,
                          pick: { c in pick(d, s, c) }, cancel: { changing = nil })
        .presentationDetents([.large])
    }
  }

  /// The row says the new name at once; the page reloads when Meeting Sync is done.
  private func pick(_ d: MeetingDetail, _ s: MeetingDetail.Speaker, _ choice: SpeakerChange.Choice) {
    changing = nil
    player.pause()
    failed = nil
    working[s.speaker] = SpeakerChange.shownAs(choice, speaker: s.speaker)
    guard case .nameSpeaker(let r, let n, let name, let person) = SpeakerChange.request(recording: d.id, speaker: s.speaker, choice: choice) else { return }
    Task {
      do { try await store.backend.nameSpeaker(recording: r, speaker: n, name: name, personId: person) }
      catch { failed = String(localized: "Couldn't change \(s.owner ? String(localized: "You") : s.label): \(PlainReason.of(error))") }
      working[s.speaker] = nil
      if let d = try? await store.backend.recording(recording.id) { detail = d }
    }
  }

  // MARK: captures

  /// The tab a capture opens on (`-screen meeting-<people|speaker-change|transcript>`, demo only).
  static var demoTab: RecordingTab {
    switch PhoneLaunch.current.screen {
    case "meeting-people", "meeting-speaker-change": .people
    case "meeting-notes": .notes
    case "meeting-transcript": .transcript
    default: .summary
    }
  }

  /// The captures: the transcript with the player part-way at 1.5× (its fourth line marked), and the speaker picker
  /// over People for a named speaker.
  private func demo() async {
    guard let screen = PhoneLaunch.current.screen, store.backend is DemoBackend, let d = detail else { return }
    switch screen {
    case "meeting-transcript":
      player.rate = 1.5
      if d.turns.count > 3 { player.seek(d.turns[3].start + 0.5) }
    case "meeting-speaker-change":
      try? await Task.sleep(for: .milliseconds(400))
      changing = d.speakers.first { !$0.owner && !$0.unnamed }
    default: break
    }
  }

  // MARK: loading

  private func load() async {
    guard recording.done else { return }
    do { detail = try await store.backend.recording(recording.id); problem = nil }
    catch { problem = PlainReason.of(error); return }
    guard let d = detail else { return }
    if d.audio != nil, player.player == nil {
      player.load(await store.backend.recordingAudio(recording.id), fallbackDuration: d.duration ?? d.turns.last?.end)
    }
    exports = MeetingScreen.write(d)
    notes = (try? await store.backend.meetingNotes(recording.id)) ?? []
    await follow()
  }

  /// Meeting Sync is still guessing who spoke: ask again shortly (as the Mac and the phone do, up to a minute).
  private func follow() async {
    for _ in 0..<12 where detail?.matching == true {
      try? await Task.sleep(nanoseconds: 5_000_000_000)
      if let d = try? await store.backend.recording(recording.id) { detail = d; exports = MeetingScreen.write(d) }
    }
  }

  /// The meeting as the three Markdown files the share menu offers (summary and transcript, summary, transcript), each
  /// in a folder of its own (the shared MeetingExport, named as the Mac and Android name them).
  static func write(_ d: MeetingDetail) -> [MeetingExport.Content: URL] {
    let contents = MeetingExport.Content.allCases
    guard let urls = try? MeetingExport.temporary(contents.map { MeetingExport.files([d], content: $0, layout: .perMeeting) }) else { return [:] }
    return Dictionary(uniqueKeysWithValues: zip(contents, urls).compactMap { c, u in u.first.map { (c, $0) } })
  }
}
