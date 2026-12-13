import AVFoundation
import QuickLook
import SwiftUI
import SuslikKit
import SuslikUI
import UniformTypeIdentifiers

// feature: files, files.sort_search
// iOS only: Files on the iPhone, one list grouped by date over SuslikKit's FilesModel (the Mac's FilesBrowser is a
// table and tiles with Quick Look thumbnails in AppKit); search, the kind filter and Quick Look to open.
struct FilesScreen: View {
  let store: Store
  @State private var model: FilesModel
  @State private var preview: URL?
  @State private var opening: String?
  @State private var requests = QuickLookRequests()

  init(store: Store) {
    self.store = store
    _model = State(initialValue: FilesModel(backend: store.backend))
  }

  var body: some View {
    List {
      ForEach(model.groups) { g in
        Section(g.title) {
          ForEach(g.rows) { r in
            Button { open(r.item) } label: { FileRowView(file: r.item, opening: opening == r.item.id) }
              .buttonStyle(.plain)
          }
        }
      }
    }
    .listStyle(.plain)
    .scrollEdgeEffectStyle(.hard, for: .all)
    .overlay {
      if model.loading && model.items.isEmpty { ProgressView() }
      else if !model.loading && model.groups.isEmpty {
        if model.query.isEmpty && model.filters.isEmpty {
          ContentUnavailableView("No Files Yet", systemImage: "folder", description: Text("Files you and Suslik send in chats show here."))
        } else {
          ContentUnavailableView.search(text: model.query)
        }
      }
    }
    .searchable(text: $model.query, prompt: Text("Search files"))
    .navigationTitle("Files")
    .toolbar {
      ToolbarItem(placement: .topBarTrailing) {
        Menu {
          Button { model.filters.types = [] } label: { Label("All", systemImage: model.filters.types.isEmpty ? "checkmark" : "") }
          ForEach(FileType.kinds) { t in
            Button {
              if model.filters.types == [t] { model.filters.types = [] } else { model.filters.types = [t] }
            } label: { Label(t.title, systemImage: model.filters.types == [t] ? "checkmark" : t.symbol) }
          }
        } label: { Image(systemName: model.filters.types.isEmpty ? "line.3.horizontal.decrease" : "line.3.horizontal.decrease.circle.fill") }
          .accessibilityLabel("Filter")
      }
    }
    .quickLookPreview($preview)
    .refreshable { await model.reload() }
    .task { if model.items.isEmpty { await model.reload() } }
  }

  /// Downloads it once (the shared FileCache), then Quick Look.
  /// A newer tap wins: an older, slower download that lands after it shows nothing.
  private func open(_ f: FileItem) {
    let n = requests.begin()
    opening = f.id
    Task {
      let u = try? await FileCache.shared.url(fileId: f.fileId, name: f.name, backend: store.backend)
      guard requests.isLatest(n) else { return }
      opening = nil
      if let u { preview = u }
    }
  }
}

// iOS only: a file's row in the iPhone's list (the Mac's are table cells and tiles).
struct FileRowView: View {
  let file: FileItem
  var opening = false

  var body: some View {
    HStack(spacing: 12) {
      let type = FileType.of(mime: file.mimeType, kind: file.kind, name: file.name)
      Image(systemName: type.symbol).font(.title3).foregroundStyle(Color.accentColor)
        .frame(width: 40, height: 40)
        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.12)))
      VStack(alignment: .leading, spacing: 2) {
        Text(file.name).font(.body).lineLimit(1).truncationMode(.middle)
        Text([file.chatTitle, ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file), Dates.short(file.date)]
          .filter { !$0.isEmpty }.joined(separator: " · "))
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 0)
      if opening { ProgressView().controlSize(.small) }
    }
    .padding(.vertical, 2)
    .contentShape(Rectangle())
  }
}

// feature: meetings, meetings.recording
// iOS only: the iPhone's list of meetings (the Mac's MeetingsList is a sections column); each row is the shared
// MeetingRow, and a meeting opens its summary, key points, decisions and action items.
struct MeetingsScreen: View {
  let store: Store
  @State private var recordings: [Recording]?
  @State private var summaries: [String: String] = [:]
  @State private var problem: String?
  @State private var query = ""
  /// Recordings sent from this iPhone (Files), above the list until the meeting is in it. feature: meetings.upload
  @State private var uploads: MeetingUploads
  @State private var picking = false

  init(store: Store) {
    self.store = store
    _uploads = State(initialValue: MeetingUploads { [weak store] in store?.backend })
  }

  // feature: live.room
  /// The in-person meeting screen (Live), and a meeting it saved, opened here.
  @State private var liveShown = false
  @State private var opened: Recording?
  private var live: PhoneLive { PhoneLive.shared }

  private var shown: [Recording] {
    let q = query.trimmingCharacters(in: .whitespaces).lowercased()
    guard !q.isEmpty else { return recordings ?? [] }
    return (recordings ?? []).filter { $0.displayTitle.lowercased().contains(q) || (summaries[$0.id] ?? "").lowercased().contains(q) }
  }

  var body: some View {
    List {
      ForEach(uploads.shown) { u in UploadRow(item: u, retry: { uploads.retry(u.id) }, cancel: { uploads.cancel(u.id) }) }
      ForEach(shown) { r in
        NavigationLink { RecordingScreen(store: store, recording: r) } label: {
          MeetingRow(recording: r, summary: summaries[r.id])
        }
        .task { await summary(r) }
      }
    }
    .listStyle(.plain)
    // feature: meetings.upload
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button { picking = true } label: { Label("Upload Recording", systemImage: "square.and.arrow.up") }
      }
    }
    .fileImporter(isPresented: $picking, allowedContentTypes: [.audio, .movie, .audiovisualContent], allowsMultipleSelection: true) { r in
      if case .success(let urls) = r { uploads.add(urls) }
    }
    .scrollEdgeEffectStyle(.hard, for: .all)
    .overlay {
      if recordings == nil, problem == nil { ProgressView() }
      else if let problem, recordings == nil {
        ContentUnavailableView("Meetings", systemImage: "waveform", description: Text(problem))
      } else if shown.isEmpty && uploads.shown.isEmpty {
        if query.isEmpty { ContentUnavailableView("No Meetings Yet", systemImage: "waveform") } else { ContentUnavailableView.search(text: query) }
      }
    }
    .searchable(text: $query, prompt: Text("Search meetings"))
    .navigationTitle("Meetings")
    .refreshable { await load() }
    .task {
      uploads.onFinished = { _ in Task { await load() } }
      if recordings == nil { await load() }
    }
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button { liveShown = true } label: {
          Label("Live", systemImage: live.active ? "record.circle" : "waveform.badge.mic")
            .labelStyle(.titleAndIcon)
            .foregroundStyle(live.active ? Color.red : Color.accentColor)
        }
        .accessibilityIdentifier("meetings.live")
      }
    }
    .sheet(isPresented: $liveShown) {
      LiveRoomScreen(live: live, store: store) { id in
        Task {
          await load()
          opened = recordings?.first { $0.id == id }
        }
      }
    }
    .navigationDestination(item: $opened) { RecordingScreen(store: store, recording: $0) }
    .task { await demoLive() }
    .task { await demoMeeting() }
  }

  /// The captures' meeting page (`-screen meeting-people`, demo only), and with a speaker's "Who is this?" picker open
  /// (`-screen meeting-speaker-change`). feature: meetings.speaker_change
  private func demoMeeting() async {
    guard let screen = PhoneLaunch.current.screen, screen.hasPrefix("meeting-"), store.backend is DemoBackend else { return }
    for _ in 0..<50 where recordings == nil { try? await Task.sleep(for: .milliseconds(100)) }
    opened = recordings?.first { $0.id == "rec_kickoff" }
  }

  /// The captures' live screens (`-screen live…`, demo only): before the start, listening with an answer, and the
  /// ends (too few words; saved, finishing and still saving, each with its answer).
  private func demoLive() async {
    guard let screen = PhoneLaunch.current.screen, screen.hasPrefix("live"), store.backend is DemoBackend, !liveShown else { return }
    // A sheet asked for while the tab is still appearing can be dropped: once the list is up.
    for _ in 0..<50 where recordings == nil { try? await Task.sleep(for: .milliseconds(100)) }
    try? await Task.sleep(for: .milliseconds(300))
    liveShown = true
    guard screen != "live" else { return }
    live.start(store: store, speed: screen == "live-listening" || screen == "live-answers" ? 2 : screen == "live-short" ? 1 : 8)
    switch screen {
    case "live-listening":
      for _ in 0..<60 where live.lines.count < 2 { try? await Task.sleep(for: .milliseconds(100)) }
      live.question = String(localized: "What did we agree on so far?")
      live.ask()
    case "live-answers":
      // The answer card's three ends side by side: answered, still thinking, and lost with Try Again.
      for _ in 0..<60 where live.lines.count < 2 { try? await Task.sleep(for: .milliseconds(100)) }
      live.question = String(localized: "What did we agree on so far?")
      live.ask()
      for _ in 0..<60 where live.answers.first?.state != "done" { try? await Task.sleep(for: .milliseconds(100)) }
      live.answers.insert(LiveAnswer(id: "demo-thinking", question: String(localized: "Who owns the next step?"), askedAt: live.elapsed), at: 0)
      live.answers.insert(LiveAnswer(id: "demo-lost", question: String(localized: "When is the follow-up?"), state: "error",
                                     error: String(localized: "The connection to the server was lost before the answer came."), askedAt: live.elapsed), at: 0)
      live.answerAdded += 1
    case "live-short":
      // The first line heard and final (a few words), then Stop.
      for _ in 0..<60 where live.partial == nil { try? await Task.sleep(for: .milliseconds(100)) }
      try? await Task.sleep(for: .milliseconds(800))
      live.stop()
    default:
      // "live-saved", "live-ending" (the server still writing the meeting) and "live-pending" (it has not said in time):
      // the whole meeting heard and a question answered, then Stop.
      if screen == "live-ending" { DemoLive.saveTime = 3600 }
      if screen == "live-pending" { DemoLive.saveTime = 3600; LiveEnd.patience = 1 }
      for _ in 0..<100 where live.lines.count < DemoLive.script.count { try? await Task.sleep(for: .milliseconds(100)) }
      live.question = String(localized: "What did we agree on so far?")
      live.ask()
      for _ in 0..<60 where live.answers.first?.state != "done" { try? await Task.sleep(for: .milliseconds(100)) }
      live.stop()
    }
  }

  private func load() async {
    do { recordings = try await store.backend.recordings(); problem = nil }
    catch { problem = PlainReason.of(error) }
  }

  /// The row's two lines: the summary's description, fetched once per processed meeting.
  private func summary(_ r: Recording) async {
    guard r.done, summaries[r.id] == nil else { return }
    summaries[r.id] = ""
    if let d = try? await store.backend.recording(r.id) {
      summaries[r.id] = d.description.isEmpty ? d.keyPoints.first ?? "" : d.description
    }
  }
}

// iOS only: one meeting on the iPhone, its summary as a page (the Mac's RecordingPage has tabs, a player and the
// transcript in its window; those come to the iPhone with the page itself, see iOS/README.md). Its people are rows with
// a sample to hear and Change… (the shared SpeakerChangePicker), as on the Mac's People tab.
struct RecordingScreen: View {
  let store: Store
  let recording: Recording
  @State private var detail: MeetingDetail?
  @State private var problem: String?
  /// feature: meetings.speaker_change
  @State private var changing: MeetingDetail.Speaker?
  /// Speakers Meeting Sync is relabelling, with the name picked (shown at once).
  @State private var working: [Int: String] = [:]
  @State private var failed: String?
  @State private var sample = SpeakerSample()

  var body: some View {
    List {
      Section {
        HStack(spacing: 12) {
          Badge(text: recording.emoji, color: MeetingLook.colors[recording.accent], size: 44, emoji: true)
          VStack(alignment: .leading, spacing: 2) {
            Text(recording.displayTitle).font(.headline)
            Text([When.listTime(recording), recording.length, detail?.place ?? ""].filter { !$0.isEmpty }.joined(separator: " · "))
              .font(.subheadline).foregroundStyle(.secondary)
          }
        }
      }
      if let d = detail {
        if !d.description.isEmpty { Section("Summary") { Text(d.description).fixedSize(horizontal: false, vertical: true) } }
        // Who spoke, right under what was said: each with a sample and Change… (feature: meetings.speaker_change).
        if !d.speakers.isEmpty {
          Section {
            ForEach(d.speakers) { s in speakerRow(d, s) }
          } header: {
            Text("People")
          } footer: {
            if let failed { Text(failed).foregroundStyle(SecretsBadge.badText) }
          }
        }
        if !d.keyPoints.isEmpty { Section("Key Points") { ForEach(d.keyPoints, id: \.self) { Text($0) } } }
        if !d.decisions.isEmpty { Section("Decisions") { ForEach(d.decisions, id: \.self) { Text($0) } } }
        if !d.actions.isEmpty {
          Section("Action Items") {
            ForEach(Array(d.actions.enumerated()), id: \.offset) { _, a in
              VStack(alignment: .leading, spacing: 2) {
                Text(a.task)
                Text([a.owner, a.due].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
              }
            }
          }
        }
      } else if let problem {
        Section { Label(problem, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText) }
      } else if recording.done {
        Section { ProgressView().frame(maxWidth: .infinity) }
      } else {
        Section { Text(recording.statusText).foregroundStyle(.secondary) }
      }
    }
    .navigationTitle(recording.displayTitle)
    .navigationBarTitleDisplayMode(.inline)
    .sheet(item: $changing) { s in
      if let d = detail {
        SpeakerChangePicker(speaker: s, talk: talk(d, s), search: { [backend = store.backend] q in (try? await backend.searchPeople(q)) ?? [] },
                            play: d.audio == nil ? nil : { play(d, s) }, playing: sample.playing,
                            pick: { c in pick(d, s, c) }, cancel: { changing = nil })
          .presentationDetents([.large])
      }
    }
    .task {
      guard recording.done else { return }
      await load()
      if PhoneLaunch.current.screen == "meeting-speaker-change", store.backend is DemoBackend {
        try? await Task.sleep(for: .milliseconds(400))
        changing = detail?.speakers.first { !$0.owner && !$0.unnamed }
      }
    }
    .onDisappear { sample.stop() }
  }

  private func load() async {
    do { detail = try await store.backend.recording(recording.id); problem = nil }
    catch { problem = PlainReason.of(error) }
  }

  private func speakerRow(_ d: MeetingDetail, _ s: MeetingDetail.Speaker) -> some View {
    let busy = working[s.speaker]
    let name = busy ?? (s.owner ? String(localized: "You") : s.label)
    // Narrow enough for the smallest iPhone: the name keeps the room, the sample and Change… in one column on every
    // row (plain buttons, the width of the widest).
    return HStack(spacing: 10) {
      Badge(text: s.owner && busy == nil ? String(localized: "You").prefix(1).uppercased() : PeopleBook.initials(s.unnamed && busy == nil ? "?" : name),
            color: s.unnamed && busy == nil ? "#8E8E93" : Badge.color(s.voice ?? name), size: 34)
      VStack(alignment: .leading, spacing: 2) {
        Text(name).font(.body.weight(.semibold)).lineLimit(1)
        if busy != nil {
          Label("Updating the meeting…", systemImage: "hourglass").font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        } else {
          Text(talk(d, s)).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
        }
      }
      .layoutPriority(1)
      Spacer(minLength: 4)
      if d.audio != nil {
        Button { play(d, s) } label: { Image(systemName: "play.circle").font(.title3) }
          .buttonStyle(.borderless).accessibilityLabel("Play a sample of this voice")
      }
      ZStack(alignment: .trailing) {
        Text("Change…").hidden()
        Text("Name…").hidden()
        Button(s.unnamed ? "Name…" : "Change…") { changing = s }
          .buttonStyle(.borderless).disabled(busy != nil)
      }
      .fixedSize()
    }
  }

  /// "Spoke 10:01 · 63%".
  private func talk(_ d: MeetingDetail, _ s: MeetingDetail.Speaker) -> String {
    let total = max(1, d.talk.values.reduce(0, +))
    let t = d.talk[s.speaker] ?? 0
    return [String(localized: "Spoke \(MeetingDetail.clock(t))"), "\(Int((t / total * 100).rounded()))%"].joined(separator: " · ")
  }

  private func play(_ d: MeetingDetail, _ s: MeetingDetail.Speaker) {
    guard let t = d.turns.filter({ $0.speaker == s.speaker }).max(by: { $0.end - $0.start < $1.end - $1.start }) else { return }
    Task { await sample.play(store.backend, recording: d.id, from: t.start, until: min(t.end, t.start + 12)) }
  }

  /// This speaker of this meeting only; the row says the new name at once and the page reloads when Meeting Sync is done.
  private func pick(_ d: MeetingDetail, _ s: MeetingDetail.Speaker, _ choice: SpeakerChange.Choice) {
    changing = nil
    sample.stop()
    failed = nil
    working[s.speaker] = SpeakerChange.shownAs(choice, speaker: s.speaker)
    guard case .nameSpeaker(let r, let n, let name, let person) = SpeakerChange.request(recording: d.id, speaker: s.speaker, choice: choice) else { return }
    Task {
      do { try await store.backend.nameSpeaker(recording: r, speaker: n, name: name, personId: person) }
      catch { failed = String(localized: "Couldn't change \(s.owner ? String(localized: "You") : s.label): \(PlainReason.of(error))") }
      working[s.speaker] = nil
      await load()
    }
  }
}

/// A speaker's sample on the iPhone: the recording streamed from that line for a few seconds. feature: meetings.speaker_change
@MainActor @Observable
final class SpeakerSample {
  private(set) var playing = false
  @ObservationIgnored private var player: AVPlayer?
  @ObservationIgnored private var loaded: String?
  @ObservationIgnored private var stopper: Any?

  func play(_ backend: Backend, recording: String, from start: Double, until end: Double) async {
    if loaded != recording || player == nil {
      guard let src = await backend.recordingAudio(recording) else { return }
      let asset = AVURLAsset(url: src.url, options: src.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": src.headers])
      stop()
      player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
      loaded = recording
    }
    guard let player else { return }
    try? AVAudioSession.sharedInstance().setCategory(.playback)
    if let stopper { player.removeTimeObserver(stopper) }
    stopper = player.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: end, preferredTimescale: 600))], queue: .main) { [weak self] in
      MainActor.assumeIsolated { self?.pause() }
    }
    await player.seek(to: CMTime(seconds: start, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    player.play()
    playing = true
  }

  func pause() { player?.pause(); playing = false }

  func stop() {
    if let stopper { player?.removeTimeObserver(stopper) }
    stopper = nil
    player?.pause()
    player = nil
    loaded = nil
    playing = false
  }
}

// feature: inbox
// iOS only: the iPhone's Inbox list (the Mac's InboxView sits in its sections' columns with a Markdown reader built
// on AppKit's text view); swipe to mark read or dismiss.
struct InboxScreen: View {
  let store: Store
  @State private var items: [InboxItem]?
  @State private var problem: String?

  var body: some View {
    List {
      ForEach(items ?? []) { i in
        HStack(alignment: .top, spacing: 12) {
          Text(i.emoji).font(.title2).frame(width: 40, height: 40)
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.accentColor.opacity(0.12)))
          VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .firstTextBaseline) {
              Text(i.title).font(.headline.weight(i.read ? .regular : .semibold)).lineLimit(2)
              Spacer(minLength: 4)
              Text(Dates.short(i.createdAt)).font(.caption).foregroundStyle(.secondary)
            }
            Text(Markdown.inline(i.body)).font(.subheadline).foregroundStyle(.secondary).lineLimit(3)
          }
          if !i.read { Circle().fill(Color.accentColor).frame(width: 8, height: 8).padding(.top, 6) }
        }
        .padding(.vertical, 2)
        .swipeActions(edge: .leading) {
          if !i.read { Button { Task { try? await store.backend.inboxRead(i.id); await load() } } label: { Label("Read", systemImage: "envelope.open") }.tint(.blue) }
        }
        .swipeActions(edge: .trailing) {
          Button(role: .destructive) { Task { try? await store.backend.inboxDismiss(i.id); await load() } } label: { Label("Dismiss", systemImage: "xmark") }
        }
      }
    }
    .listStyle(.plain)
    .overlay {
      if items == nil, problem == nil { ProgressView() }
      else if let problem, items == nil { ContentUnavailableView("Inbox", systemImage: "tray", description: Text(problem)) }
      else if items?.isEmpty == true { ContentUnavailableView("Nothing in Your Inbox", systemImage: "tray", description: Text("What Suslik tells you on its own shows here.")) }
    }
    .navigationTitle("Inbox")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await load() }
    .task { await load() }
  }

  private func load() async {
    do { items = try await store.backend.inbox(); problem = nil }
    catch { problem = PlainReason.of(error) }
  }
}

// feature: chat.favourites, chats.sync.pins_favourites
// iOS only: the iPhone's Favourites list (the Mac's is a place in its sidebar with its AppKit rows).
struct FavouritesScreen: View {
  @Bindable var store: Store

  var body: some View {
    List(store.favourites) { f in
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text(f.chatTitle.isEmpty ? String(localized: "Chat") : f.chatTitle).font(.caption.weight(.semibold)).foregroundStyle(Color.accentColor)
          Spacer()
          Text(Dates.short(f.message.date)).font(.caption).foregroundStyle(.secondary)
        }
        Text(Markdown.inline(f.message.text)).lineLimit(4)
      }
      .padding(.vertical, 2)
    }
    .listStyle(.plain)
    .overlay {
      if store.favourites.isEmpty { ContentUnavailableView("No Favourites", systemImage: "star", description: Text("Messages you star show here.")) }
    }
    .navigationTitle("Favourites")
    .navigationBarTitleDisplayMode(.inline)
    .task { await store.loadFavourites() }
  }
}
