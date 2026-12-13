import SwiftUI
import SuslikKit
import SuslikUI
import UniformTypeIdentifiers

// feature: meetings
/// Meeting Sync's recordings, newest first: picture, title, two lines of summary, date and length. ⌘-click several and
/// "Ask Суслик" about them together.
struct MeetingsList: View {
  @Bindable var sections: Sections
  @State private var search = ""
  @FocusState private var searchFocused: Bool
  @State private var dropping = false

  private var visible: [Recording] { sections.recordings.filter { $0.matches(search, summary: sections.summaries[$0.id]) } }

  var body: some View {
    List(selection: $sections.meetingSelection) {
      // feature: meetings.upload
      if !sections.uploads.shown.isEmpty {
        Section {
          ForEach(sections.uploads.shown) { u in
            UploadRow(item: u, retry: { sections.uploads.retry(u.id) }, cancel: { sections.uploads.cancel(u.id) })
              .selectionDisabled()
          }
        }
      }
      ForEach(visible) { r in
        MeetingRow(recording: r, summary: sections.summaries[r.id]).tag(r.id)
          .task { await sections.loadSummary(r) }
          .contextMenu {
            let ids = sections.meetingSelection.contains(r.id) ? Array(sections.meetingSelection) : [r.id]
            Button(ids.count > 1 ? "Ask Суслик About \(ids.count) Meetings" : "Discuss in a Chat") { Task { await sections.discuss(ids) } }
            Button(ids.count > 1 ? String(localized: "Save \(ids.count) Meetings…") : String(localized: "Save Meeting…")) {
              MeetingExportUI.save(ids, sections: sections)
            }
            Button(ids.count > 1 ? String(localized: "Share \(ids.count) Meetings…") : String(localized: "Share Meeting…")) {
              MeetingExportUI.share(ids, sections: sections)
            }
            if r.place?.lat != nil {
              Button("Show on Map") { sections.mapPlace = nil; NotificationCenter.default.post(name: .suslikShow, object: "map:\(r.id)") }
            }
          }
      }
    }
    .listStyle(.sidebar)
    // feature: meetings.upload
    // A recording from this Mac: the button at the foot of the list, or an audio or video file dropped on it.
    .safeAreaInset(edge: .bottom, spacing: 0) {
      HStack {
        Button { MeetingUploadPanel.pick(sections.uploads) } label: { Label("Upload Recording…", systemImage: "square.and.arrow.up") }
          .buttonStyle(.borderless)
          .foregroundStyle(.secondary)
          .help("Send an audio or video recording from this Mac to your meetings")
        Spacer()
      }
      .padding(.horizontal, 14).padding(.vertical, 10)
    }
    .dropDestination(for: URL.self) { urls, _ in sections.uploads.add(urls.filter(\.isFileURL)) > 0 } isTargeted: { dropping = $0 }
    .overlay {
      if dropping {
        RoundedRectangle(cornerRadius: 10).strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [7]))
          .padding(6).allowsHitTesting(false)
      }
    }
    .overlay {
      if visible.isEmpty && sections.uploads.shown.isEmpty {
        if sections.meetingsFresh.problem != nil, sections.recordings.isEmpty {
          LoadProblemView(freshness: sections.meetingsFresh, title: "Can't load the meetings", icon: "waveform")
        } else if sections.meetingsLoaded || !search.isEmpty {
          ContentUnavailableView(search.isEmpty ? "No meetings yet" : "Nothing found", systemImage: search.isEmpty ? "waveform" : "magnifyingglass",
                                 description: Text(search.isEmpty ? "Recordings from Meeting Sync show up here." : ""))
        } else {
          ProgressView()
        }
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search Meetings")
    .searchFocused($searchFocused)
    .onReceive(NotificationCenter.default.publisher(for: .suslikSearch)) { _ in searchFocused = true }
    .task {
      Task { await sections.naming.adopt() }
      await sections.loadMeetings()
      if sections.meetingSelection.isEmpty, let first = sections.recordings.first(where: \.done) { sections.meetingSelection = [first.id] }
      // While the list is on screen, new meetings appear on their own (cancelled when the view goes away).
      while !Task.isCancelled {
        try? await Task.sleep(for: .seconds(60))
        if Task.isCancelled { break }
        await sections.loadMeetings(force: true)
      }
    }
    .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
      Task { await sections.loadMeetings() }
    }
  }
}

// feature: meetings.upload
/// The open panel for a recording (audio or video), several at once.
enum MeetingUploadPanel {
  @MainActor static func pick(_ uploads: MeetingUploads) {
    let p = NSOpenPanel()
    p.title = String(localized: "Upload Recording")
    p.prompt = String(localized: "Upload")
    p.message = String(localized: "Pick audio or video recordings of meetings. They are transcribed and summarised on your server.")
    p.allowsMultipleSelection = true
    p.canChooseDirectories = false
    p.allowedContentTypes = [.audio, .movie, .audiovisualContent]
    guard p.runModal() == .OK else { return }
    uploads.add(p.urls)
  }
}

/// Several meetings picked: what they are, and Ask Суслик (as Mail shows "3 messages selected").
struct MeetingsSelection: View {
  let sections: Sections
  let ids: Set<String>

  var body: some View {
    let picked = sections.recordings.filter { ids.contains($0.id) }
    SelectionSummary(title: String(localized: "\(picked.count) Meetings Selected"), lines: picked.map { "\($0.displayTitle) · \(When.short($0.start))" }) {
      ForEach(picked.prefix(5)) { r in Badge(text: r.emoji, color: MeetingLook.colors[r.accent], size: 54, emoji: true).selectionStackIcon(in: Badge.tile(54)) }
    } actions: {
      Button { Task { await sections.discuss(picked.map(\.id)) } } label: { Label("Ask Суслик", systemImage: "bubble.left.and.text.bubble.right") }
        .buttonStyle(.borderedProminent).controlSize(.large)
      Text("A new chat that has read these meetings.").font(.caption).foregroundStyle(.secondary)
      HStack {
        Button { MeetingExportUI.save(picked.map(\.id), sections: sections) } label: {
          Label("Save \(picked.count) Meetings…", systemImage: "square.and.arrow.down")
        }
        Button { MeetingExportUI.share(picked.map(\.id), sections: sections) } label: {
          Label("Share…", systemImage: "square.and.arrow.up")
        }
      }
      .controlSize(.large)
    }
  }
}

// feature: meetings.recording
/// One recording: the header (date · length · place), tabs (Summary, Transcript, People, Notes) and the player.
struct RecordingPage: View {
  @Bindable var sections: Sections
  let id: String
  @State private var detail: MeetingDetail?
  @State private var error: String?
  @State private var player = AudioPlayer()
  @State private var notes: [NoteRow]?
  /// When the detail was fetched: a naming that finished after it still shows its name until the page reloads.
  @State private var loadedAt = Date.distantPast
  /// The moment it was opened at (marked in the transcript even without audio).
  @State private var moment: Double?
  /// How fresh the page is (what this Mac kept shows first). feature: offline.cache
  private var fresh: Freshness { sections.recordingFresh }

  private var row: Recording? { sections.recording(id) }

  /// The meeting as it will be once the namings under way are made (the new name at once, in the rows and the
  /// transcript). feature: meetings.voice_naming_progress
  private var shown: MeetingDetail? { detail?.showing(sections.naming.jobs, loadedAt: loadedAt) }

  /// The namings of this meeting's speakers and voices, above its tabs on every tab.
  private var changes: [NamingJob] {
    sections.naming.shown(recording: id, voices: Set(detail?.speakers.compactMap(\.voice) ?? []))
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      if !changes.isEmpty {
        NamingBanners(sections: sections, jobs: changes)
          .padding(.horizontal, 24).padding(.bottom, 12)
          .frame(maxWidth: 808, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
      }
      Picker("", selection: $sections.recordingTab) { ForEach(RecordingTab.allCases) { Text($0.title).tag($0) } }
        .pickerStyle(.segmented).labelsHidden().fixedSize()
        .padding(.bottom, 10)
      Divider()
      Group {
        if let d = shown {
          switch sections.recordingTab {
          case .summary: ScrollView { SummaryTab(detail: d).padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading) }
          case .transcript: TranscriptTab(detail: d, player: player, moment: moment) { n in change(n) }
          case .people:
            ScrollView {
              SpeakersTab(sections: sections, detail: d, player: player) { n in change(n) }
                .padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
            }
          case .notes: NotesTab(notes: notes)
          }
        } else if let error, row?.done == false || fresh.problem == nil {
          // A recording that failed says so and why (Meeting Sync's reason), never that it is still being worked on.
          let failed = row?.failed == true
          ContentUnavailableView(failed ? String(localized: "Processing failed") : row?.done == false ? row?.statusText ?? "Processing…" : "Can't show this meeting",
                                 systemImage: row?.done == false && !failed ? "hourglass" : "exclamationmark.triangle",
                                 description: Text(failed ? row?.reason ?? String(localized: "Your server didn't say why.")
                                                   : row?.done == false ? String(localized: "Suslik is still working on this recording.") : error))
        } else if fresh.problem != nil {
          LoadProblemView(freshness: fresh, title: "Can't show this meeting")
        } else {
          ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      if detail?.audio != nil {
        Divider()
        PlayerBar(player: player).background(.bar)
      }
    }
    .navigationTitle(detail?.title ?? row?.displayTitle ?? "Meeting")
    // feature: meetings.speaker_change
    .sheet(item: Binding(get: { sections.speakerChange.flatMap { $0.recording == id ? $0 : nil } }, set: { sections.speakerChange = $0 })) { t in
      if let d = shown, let s = d.speakers.first(where: { $0.speaker == t.speaker }) {
        SpeakerChangePicker(speaker: s, talk: SpeakerTalk.line(d, s), search: { [backend = sections.backend] q in (try? await backend.searchPeople(q)) ?? [] },
                            play: d.audio == nil ? nil : { SpeakerTalk.sample(d, s, player: player) }, playing: player.playing,
                            pick: { c in pick(d, s, c) }, cancel: { sections.speakerChange = nil })
          .frame(width: 460, height: 580)
      }
    }
    .namingProgress(sections)
    .task(id: id) { await load() }
    // A naming finished (here or anywhere): the transcript and the speakers again, in place (the scroll stays).
    .onChange(of: sections.naming.revision) { _, _ in Task { await reload() } }
    .onChange(of: sections.meetingSeek) { _, _ in if detail != nil { seek() } }
    .onDisappear { player.stop() }
  }

  /// "Change…" on a speaker (People) or a line's speaker (Transcript). feature: meetings.speaker_change
  private func change(_ speaker: Int) { sections.speakerChange = SpeakerChangeTarget(recording: id, speaker: speaker) }

  /// The pick: this speaker of this meeting only, shown at once, followed like any naming.
  private func pick(_ d: MeetingDetail, _ s: MeetingDetail.Speaker, _ choice: SpeakerChange.Choice) {
    sections.speakerChange = nil
    player.pause()
    sections.startNaming(SpeakerChange.request(recording: d.id, speaker: s.speaker, choice: choice),
                         label: s.owner ? String(localized: "You") : s.label, optimistic: SpeakerChange.shownAs(choice, speaker: s.speaker))
  }

  /// Opened at a moment (a search hit in the transcript): the player there, the transcript scrolled to its line.
  /// feature: search.universal
  private func seek() {
    guard let s = sections.meetingSeek, s.id == id else { return }
    sections.meetingSeek = nil
    sections.recordingTab = .transcript
    if detail?.audio != nil { player.seek(s.t) }
    moment = s.t
  }

  /// The buttons with their words where the title fits beside them on one line, else as symbols: in a narrow column
  /// the title was broken ("Kick-" / "off") beside a button cut to "Обс…" (Looks run 43961059552,
  /// 26-recording-transcript at 900 in Russian).
  private var header: some View {
    ViewThatFits(in: .horizontal) {
      header(compact: false)
      header(compact: true)
    }
  }

  private func header(compact: Bool) -> some View {
    HStack(alignment: .center, spacing: 14) {
      let title = detail?.title ?? row?.displayTitle ?? ""
      let picture = detail?.emoji ?? row?.picture
      Badge(text: MeetingLook.emoji(picture, id: id), color: MeetingLook.color(picture, id: id), size: 48, emoji: true)
      VStack(alignment: .leading, spacing: 3) {
        Text(title).font(.title2.weight(.semibold)).lineLimit(compact ? 2 : 1).textSelection(.enabled)
        // (Its wish for one long line does not decide which form the buttons take.)
        Text(meta).font(.callout).foregroundStyle(.secondary).lineLimit(1).frame(idealWidth: 200, alignment: .leading)
      }
      Spacer(minLength: 8)
      Button { MeetingExportUI.save([id], sections: sections) } label: {
        if compact { Label("Save", systemImage: "square.and.arrow.down").labelStyle(.iconOnly) } else { Label("Save", systemImage: "square.and.arrow.down") }
      }
      .controlSize(.large)
      .help("Save this meeting's summary and transcript as a Markdown file")
      Button { MeetingExportUI.share([id], sections: sections) } label: {
        if compact { Label("Share", systemImage: "square.and.arrow.up").labelStyle(.iconOnly) } else { Label("Share", systemImage: "square.and.arrow.up") }
      }
      .controlSize(.large)
      .help("Share this meeting's summary and transcript as a Markdown file")
      // feature: meetings.discuss
      Button { Task { await sections.discuss([id]) } } label: {
        if compact { Label("Discuss in a Chat", systemImage: "bubble.left.and.text.bubble.right").labelStyle(.iconOnly) }
        else { Label("Discuss in a Chat", systemImage: "bubble.left.and.text.bubble.right") }
      }
        .controlSize(.large)
        .help("A new chat with Суслик that has read this meeting")
    }
    .padding(.horizontal, 24).padding(.top, 18).padding(.bottom, 12)
  }

  private var meta: String {
    var parts: [String] = []
    if let s = detail?.start ?? row?.start { parts.append(When.long(s)) }
    if let d = detail?.duration ?? row?.duration { parts.append(MeetingDetail.clock(d)) }
    if let p = detail?.place ?? row?.place?.label { parts.append(p) }
    return parts.joined(separator: " · ")
  }

  private func load() async {
    detail = nil; error = nil; notes = nil
    fresh.reset()
    // The list's row (title, status) meanwhile, not first: the page does not wait for the whole list.
    Task { await sections.loadMeetings() }
    // What this Mac has of it at once (this run's, or kept from the last), then the server's. feature: offline.cache
    if let held = sections.details[id] { detail = held; loadedAt = Date(); fresh.showKept(at: Date()) }
    let sections = sections, id = id
    await fresh.load({ try await sections.detail(id, reload: true) }) { d in detail = d; loadedAt = Date() }
    if let d = detail {
      if d.audio != nil { player.load(await sections.backend.recordingAudio(id), fallbackDuration: d.duration ?? d.turns.last?.end) }
      seek()
      // Meeting Sync is still guessing who spoke: ask again shortly (as the phone does, up to a minute).
      for _ in 0..<12 where detail?.matching == true && fresh.state == .fresh {
        try? await Task.sleep(nanoseconds: 5_000_000_000)
        if let d = try? await sections.detail(id, reload: true) { detail = d; loadedAt = Date() }
      }
    } else if case .server(let words)? = fresh.problem { error = words }
    let notesFresh = Freshness(keeps: sections.backend.keepsAnswers)
    await notesFresh.load({ try await sections.backend.meetingNotes(id) }) { notes = $0 }
    if notes == nil { notes = [] }
  }

  private func reload() async {
    if let d = try? await sections.detail(id, reload: true) { detail = d; loadedAt = Date() }
    await sections.loadPeople(force: true)
  }
}

private struct SummaryTab: View {
  let detail: MeetingDetail
  var body: some View {
    VStack(alignment: .leading, spacing: 20) {
      if !detail.description.isEmpty { Text(detail.description).font(.title3).fixedSize(horizontal: false, vertical: true).textSelection(.enabled) }
      if !detail.keyPoints.isEmpty {
        InspectorSection("Key points") { ForEach(detail.keyPoints, id: \.self) { Label($0, systemImage: "circle.fill").labelStyle(DotLabel()) } }
      }
      if !detail.decisions.isEmpty {
        InspectorSection("Decisions") { ForEach(detail.decisions, id: \.self) { Label($0, systemImage: "checkmark.seal").labelStyle(DotLabel(small: false)) } }
      }
      if !detail.actions.isEmpty {
        InspectorSection("Action items") {
          ForEach(detail.actions, id: \.self) { a in
            VStack(alignment: .leading, spacing: 1) {
              Label(a.task, systemImage: "circle").labelStyle(DotLabel(small: false))
              Text([a.owner, a.due].filter { !$0.isEmpty }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary).padding(.leading, 26)
            }
          }
        }
      }
      if detail.description.isEmpty && detail.keyPoints.isEmpty && detail.decisions.isEmpty && detail.actions.isEmpty {
        Text("No summary for this meeting.").foregroundStyle(.secondary)
      }
    }
  }
}

struct DotLabel: LabelStyle {
  var small = true
  func makeBody(configuration: Configuration) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      configuration.icon.font(small ? .system(size: 5) : .body).foregroundStyle(Color.accentColor).frame(width: 18)
        .alignmentGuide(.firstTextBaseline) { small ? $0[.bottom] + 4 : $0[.firstTextBaseline] }
      configuration.title.fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
  }
}

// feature: meetings.transcript
/// The transcript as speaker turns with their times; a click plays from that line, the line playing is marked.
private struct TranscriptTab: View {
  let detail: MeetingDetail
  let player: AudioPlayer
  var moment: Double?
  /// "Change Speaker…" on a line: who said it. feature: meetings.speaker_change
  var change: (Int) -> Void = { _ in }

  private var current: Int? {
    let at = player.time > 0 ? player.time : moment ?? 0
    guard at > 0 else { return nil }
    return detail.turns.last { $0.start <= at + 0.01 }?.index
  }

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 2) {
          ForEach(detail.turns) { t in
            let first = t.index == 0 || detail.turns[t.index - 1].speaker != t.speaker
            Button { player.play(from: t.start) } label: {
              HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(MeetingDetail.clock(t.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 52, alignment: .trailing)
                VStack(alignment: .leading, spacing: 2) {
                  if first {
                    Text(detail.name(of: t.speaker)).font(.subheadline.weight(.semibold))
                      .foregroundStyle(Color(hex: Badge.color("s\(t.speaker)")) ?? .accentColor)
                  }
                  Text(t.text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }
              }
              .padding(.vertical, 5).padding(.horizontal, 10)
              .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(current == t.index ? Color.accentColor.opacity(0.14) : .clear))
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, first && t.index > 0 ? 8 : 0)
            .help("Play from \(MeetingDetail.clock(t.start))")
            .contextMenu {
              Button("Play from Here") { player.play(from: t.start) }
              Button("Copy") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(t.text, forType: .string) }
              Divider()
              Button("Change Who “\(detail.name(of: t.speaker))” Is…") { change(t.speaker) }
            }
            .id(t.index)
          }
        }
        .padding(.horizontal, 14).padding(.vertical, 16)
        .frame(maxWidth: 820, alignment: .leading)
        .frame(maxWidth: .infinity)
      }
      .overlay { if detail.turns.isEmpty { ContentUnavailableView("No transcript", systemImage: "text.quote") } }
      .onChange(of: current) { _, c in
        if let c, player.playing { withAnimation { proxy.scrollTo(c, anchor: .center) } }
      }
      // Opened at a moment: that line in the middle, marked (feature: search.universal).
      .task(id: moment) {
        guard moment != nil else { return }
        try? await Task.sleep(nanoseconds: 150_000_000)
        if let c = current { withAnimation { proxy.scrollTo(c, anchor: .center) } }
      }
    }
  }
}

// feature: meetings.people
// feature: meetings.speaker_change
/// Who spoke, how much, and who each of them is: "Name…" for a voice nobody has named yet, "Change…" for one that is
/// someone else.
private struct SpeakersTab: View {
  let sections: Sections
  let detail: MeetingDetail
  let player: AudioPlayer
  let change: (Int) -> Void
  /// Narrow (a 900 pt window): no Open column, the names keep the room (Open stays in the row's menu).
  @State private var narrow = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      ForEach(detail.speakers) { s in
        // feature: meetings.voice_naming_progress
        let change = sections.naming.job(recording: detail.id, speaker: s.speaker, voice: s.voice)
        let working = change?.isRunning == true
        HStack(spacing: 12) {
          Badge(text: s.owner ? String(localized: "You").prefix(1).uppercased() : PeopleBook.initials(s.unnamed ? "?" : s.label),
                color: s.unnamed ? "#8E8E93" : Badge.color(s.voice ?? s.label), size: 36)
          VStack(alignment: .leading, spacing: 2) {
            Text(title(s)).font(.headline).lineLimit(1)
            // While Meeting Sync works on it, the step in place of the line (the new name is already the title).
            if let change, change.isRunning || change.isFailed {
              NamingRowStatus(job: change) { sections.namingSheet = NamingSheetTarget(id: change.id) }
            } else {
              Text(subtitle(s)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
            }
          }
          Spacer(minLength: 8)
          // feature: people.voices.hear
          Button { SpeakerTalk.sample(detail, s, player: player) } label: { Image(systemName: "play.circle") }
            .buttonStyle(.borderless).font(.title3).help("Play a sample of this voice")
          // As wide as the widest action on every row: the buttons in one column (they followed each row's own
          // button, or none: Looks run 43967703110, 27-recording-people).
          if !narrow {
            ZStack {
              if detail.speakers.contains(where: { !$0.unnamed && !$0.owner && $0.person != nil }) { Button("Open") {}.hidden() }
              if !s.unnamed, !s.owner, let p = s.person {
                Button("Open") { NotificationCenter.default.post(name: .suslikShow, object: "person:\(p)") }
                  .help("Their page")
              }
            }
          }
          ZStack(alignment: .trailing) {
            Button("Change…") {}.hidden()
            Button("Name…") {}.hidden()
            if let change, change.isFailed, change.canRetry {
              Button("Try Again") { sections.naming.retry(change.id) }
            } else {
              Button(s.unnamed ? "Name…" : "Change…") { self.change(s.speaker) }
                .help(s.unnamed ? "Say who this voice is" : "This speaker is someone else: pick who")
            }
          }
          // Nothing more to ask about this voice until Meeting Sync is done with it.
          .disabled(working)
        }
        .padding(.vertical, 8)
        .contextMenu {
          Group {
            Button(s.unnamed ? "Name This Voice…" : "Change Who This Is…") { self.change(s.speaker) }
            if !s.unnamed, !s.owner, let p = s.person {
              Button("Open Their Page") { NotificationCenter.default.post(name: .suslikShow, object: "person:\(p)") }
            }
            if !s.unnamed {
              // feature: people.voices.not_speaker
              Button(s.owner ? "Not Me" : "Not \(s.label)") { not(s) }
            }
          }
          // (Only the menu: the sample stays playable while Meeting Sync works.)
          .disabled(working)
        }
        Divider()
      }
      if detail.matching {
        Label("Working out who the other voices are…", systemImage: "hourglass").foregroundStyle(.secondary).padding(.top, 10)
      }
    }
    .onGeometryChange(for: Bool.self) { $0.size.width < 520 } action: { narrow = $0 }
  }

  private func title(_ s: MeetingDetail.Speaker) -> String {
    if s.owner { return String(localized: "You") }
    guard s.unnamed else { return s.label }
    return s.guess.map { String(localized: "\(s.label) · Likely \($0.name)") } ?? String(localized: "\(s.label) · Name this voice")
  }

  private func subtitle(_ s: MeetingDetail.Speaker) -> String {
    var line = SpeakerTalk.line(detail, s)
    if s.unnamed, let c = s.guess?.confidence { line += " · " + String(localized: "\(Int((c * 100).rounded()))% sure") }
    return line
  }

  /// "Not <name>": followed like a naming, the row unnamed again at once.
  private func not(_ s: MeetingDetail.Speaker) {
    sections.naming.start(.notSpeaker(recording: detail.id, speaker: s.speaker, person: s.owner ? "me" : s.person ?? s.label),
                          label: s.owner ? String(localized: "You") : s.label, optimistic: String(localized: "Speaker \(s.speaker + 1)"))
  }
}

/// A speaker's talk and sample, for its row and its picker.
enum SpeakerTalk {
  /// "Spoke 10:01 · 63%".
  static func line(_ d: MeetingDetail, _ s: MeetingDetail.Speaker) -> String {
    let total = max(1, d.talk.values.reduce(0, +))
    let talk = d.talk[s.speaker] ?? 0
    return [String(localized: "Spoke \(MeetingDetail.clock(talk))"), "\(Int((talk / total * 100).rounded()))%"].joined(separator: " · ")
  }

  /// The voice's longest line, played from the recording itself.
  @MainActor static func sample(_ d: MeetingDetail, _ s: MeetingDetail.Speaker, player: AudioPlayer) {
    guard let t = d.turns.filter({ $0.speaker == s.speaker }).max(by: { $0.end - $0.start < $1.end - $1.start }) else { NSSound.beep(); return }
    player.play(from: t.start, until: min(t.end, t.start + 12))
  }
}

/// The speaker whose picker is open.
struct SpeakerChangeTarget: Identifiable, Hashable {
  var recording: String
  var speaker: Int
  var id: String { "\(recording):\(speaker)" }
}

// feature: meetings.notes
private struct NotesTab: View {
  let notes: [NoteRow]?
  var body: some View {
    List {
      ForEach(notes ?? []) { n in
        Button { NotificationCenter.default.post(name: .suslikShow, object: "note:\(n.path)") } label: { NoteRowView(note: n) }.buttonStyle(.plain)
      }
    }
    .overlay {
      if notes == nil { ProgressView() } else if notes?.isEmpty == true {
        ContentUnavailableView("No notes", systemImage: "note.text", description: Text("Notes in the vault about this meeting show up here."))
      }
    }
  }
}

/// A voice to name: a speaker in a recording, or a voice from People ▸ Voices to Name.
struct NamingTarget: Identifiable {
  var recording: String?
  var speaker: MeetingDetail.Speaker?
  var voice: String?
  var label: String
  var id: String { (recording ?? "") + ":\(speaker?.speaker ?? -1):" + (voice ?? "") }
}

// feature: people.voices.name_speaker, people.voices.skip
/// "Who is Speaker 3?": the likely people first, It's Me, any person in the registry, a new one, or Skip.
struct NamingSheet: View {
  let sections: Sections
  let target: NamingTarget
  let done: () -> Void
  @Environment(\.dismiss) private var dismiss
  @State private var query = ""
  @State private var suggestions: [VoiceInfo.Suggestion] = []
  @State private var found: [PersonEntry] = []
  @State private var heard: Int = 0
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 3) {
        Text("Who is \(target.label)?").font(.title2.weight(.semibold))
        if heard > 1 { Text("Heard in \(heard) meetings.").foregroundStyle(.secondary) }
      }
      if !suggestions.isEmpty {
        VStack(alignment: .leading, spacing: 6) {
          Text("Likely").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
          ForEach(suggestions, id: \.self) { s in
            Button { name(s.name, personId: s.personId) } label: {
              HStack {
                Badge(text: PeopleBook.initials(s.name), color: Badge.color(s.personId ?? s.name), size: 28)
                VStack(alignment: .leading, spacing: 1) {
                  Text(s.name)
                  if let w = s.why { Text(w).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
                }
                Spacer()
                if let sc = s.score { Text("\(Int((sc * 100).rounded()))% match").font(.caption).foregroundStyle(.secondary) }
              }
              .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
      TextField("Search people or type a new name", text: $query).textFieldStyle(.roundedBorder)
      List {
        ForEach(found) { p in
          Button { name(p.name, personId: p.id.hasPrefix("p_") ? p.id : nil) } label: {
            HStack {
              Badge(text: PeopleBook.initials(p.name), color: Badge.color(p.id), size: 24)
              Text(p.name)
              Spacer()
              Text(String(localized: "\(p.meetings) meetings")).font(.caption).foregroundStyle(.secondary)
            }
            .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
        }
        let typed = query.trimmingCharacters(in: .whitespaces)
        if !typed.isEmpty, !found.contains(where: { $0.name.caseInsensitiveCompare(typed) == .orderedSame }) {
          Button { name(typed, personId: nil) } label: { Label("Create New Person “\(typed)”", systemImage: "person.badge.plus") }.buttonStyle(.plain)
        }
      }
      .listStyle(.bordered)
      .frame(minHeight: 160)
      if let error { Text(error).foregroundStyle(.red).font(.callout) }
      HStack {
        Button("It's Me") { name("me", personId: nil) }
        if target.voice != nil {
          Button("Skip") { skip() }.help("Don't ask about this voice again")
        }
        Spacer()
        if busy { ProgressView().controlSize(.small) }
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
      }
    }
    .disabled(busy)
    .padding(20)
    .frame(width: 440, height: 520)
    .task { await loadSuggestions() }
    .task(id: query) {
      try? await Task.sleep(nanoseconds: 200_000_000)
      found = (try? await sections.backend.searchPeople(query)) ?? []
    }
  }

  private func loadSuggestions() async {
    var list: [VoiceInfo.Suggestion] = []
    if let g = target.speaker?.guess {
      let sure = g.confidence.map { "\(Int(($0 * 100).rounded()))% sure from the transcript" } ?? "From the transcript"
      list.append(.init(name: g.name, personId: g.personId, score: nil, why: [sure, g.evidence].compactMap { $0 }.joined(separator: ": ")))
    }
    if let v = target.voice, let info = try? await sections.backend.voice(v) {
      heard = info.meetings
      list += info.suggestions.filter { s in !list.contains { $0.name == s.name } }
    }
    suggestions = Array(list.prefix(3))
  }

  /// The sheet closes at once: the row shows the name and Meeting Sync's progress while it works (it used to close
  /// before anything was relabelled, and the old name stayed: owner). feature: meetings.voice_naming_progress
  private func name(_ name: String, personId: String?) {
    let shownAs = name == "me" ? String(localized: "You") : name
    if let r = target.recording, let s = target.speaker {
      sections.startNaming(.nameSpeaker(recording: r, speaker: s.speaker, name: name, personId: personId), label: target.label, optimistic: shownAs)
    } else if let v = target.voice {
      sections.startNaming(.nameVoice(voice: v, name: name, personId: personId), label: target.label, optimistic: shownAs)
    }
    dismiss()
  }

  private func skip() {
    guard let v = target.voice else { return }
    Task {
      busy = true
      do { try await sections.backend.skipVoice(v); done(); dismiss() } catch { self.error = Sections.message(error) }
      busy = false
    }
  }
}
