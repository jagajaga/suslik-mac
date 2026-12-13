import SwiftUI
import SuslikKit
import SuslikUI

// feature: meetings.recording
// iOS only: one meeting on the iPhone, its tabs (Summary, Transcript, People) as a segmented control over the
// page and the player as a bar under it (the Mac's RecordingPage is a pane of its window, with a toolbar and menus).
// The transcript and the player are the shared ones.
struct MeetingScreen: View {
  let store: Store
  let recording: Recording
  @State private var tab: RecordingTab
  @State private var detail: MeetingDetail?
  @State private var problem: String?
  @State private var player = AudioPlayer()
  /// A named speaker's page, from the transcript or People. feature: people.person
  @State private var person: PersonRoute?

  /// The tabs this page has so far (the Notes tab comes with the notes, export and discuss).
  static let tabs: [RecordingTab] = [.summary, .transcript, .people]

  init(store: Store, recording: Recording, tab: RecordingTab = .summary) {
    self.store = store
    self.recording = recording
    _tab = State(initialValue: tab)
  }

  var body: some View {
    VStack(spacing: 0) {
      if recording.done {
        Picker("Show", selection: $tab) { ForEach(MeetingScreen.tabs) { Text($0.title).tag($0) } }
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
    .navigationDestination(item: $person) { PersonScreen(store: store, route: $0) }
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
        MeetingTranscript(detail: d, player: player, speaker: { tapped($0, in: d) })
      case .people: people(d)
      case .notes: EmptyView()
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
        if d.matching { Label("Working out who the other voices are…", systemImage: "hourglass") }
      }
    }
  }

  private func speakerRow(_ d: MeetingDetail, _ s: MeetingDetail.Speaker) -> some View {
    HStack(spacing: 12) {
      Badge(text: s.owner ? String(localized: "You").prefix(1).uppercased() : PeopleBook.initials(s.unnamed ? "?" : s.label),
            color: s.unnamed ? "#8E8E93" : Badge.color(s.voice ?? s.label), size: 36)
      VStack(alignment: .leading, spacing: 2) {
        Text(title(s)).font(.headline).lineLimit(1)
        Text(talk(d, s)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 4)
      if d.audio != nil {
        Button { player.sample(d, speaker: s.speaker) } label: { Image(systemName: "play.circle").font(.title2) }
          .buttonStyle(.borderless).accessibilityLabel("Play a sample of this voice")
      }
    }
    .contentShape(Rectangle())
    .onTapGesture { tapped(s.speaker, in: d) }
  }

  private func title(_ s: MeetingDetail.Speaker) -> String {
    if s.owner { return String(localized: "You") }
    guard s.unnamed else { return s.label }
    return s.guess.map { String(localized: "\(s.label) · Likely \($0.name)") } ?? s.label
  }

  /// "Spoke 10:01 · 63%", and how sure a guess is for an unnamed speaker.
  private func talk(_ d: MeetingDetail, _ s: MeetingDetail.Speaker) -> String {
    guard s.unnamed, let c = s.guess?.confidence else { return d.talkLine(s.speaker) }
    return d.talkLine(s.speaker) + " · " + String(localized: "\(Int((c * 100).rounded()))% sure")
  }

  // MARK: actions

  /// A speaker's name tapped (in the transcript or People): their page when they are someone.
  private func tapped(_ n: Int, in d: MeetingDetail) {
    guard let s = d.speakers.first(where: { $0.speaker == n }), !s.owner, !s.unnamed, let p = s.person else { return }
    person = PersonRoute(id: p, name: s.label)
  }

  // MARK: captures

  /// The tab a capture opens on (`-screen meeting-<people|transcript>`, demo only).
  static var demoTab: RecordingTab {
    switch PhoneLaunch.current.screen {
    case "meeting-people": .people
    case "meeting-transcript": .transcript
    default: .summary
    }
  }

  /// The captures: the transcript with the player part-way at 1.5× (its fourth line marked).
  private func demo() async {
    guard PhoneLaunch.current.screen == "meeting-transcript", store.backend is DemoBackend, let d = detail else { return }
    player.rate = 1.5
    if d.turns.count > 3 { player.seek(d.turns[3].start + 0.5) }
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
    await follow()
  }

  /// Meeting Sync is still guessing who spoke: ask again shortly (as the Mac and the phone do, up to a minute).
  private func follow() async {
    for _ in 0..<12 where detail?.matching == true {
      try? await Task.sleep(nanoseconds: 5_000_000_000)
      if let d = try? await store.backend.recording(recording.id) { detail = d }
    }
  }
}
