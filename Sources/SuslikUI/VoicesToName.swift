import SwiftUI
import SuslikKit

// feature: people.voices.to_name
/// The voices Meeting Sync heard but nobody named, on the Mac (People ▸ Voices to Name) and the iPhone (People ▸
/// Voices to Name): who they might be, a sample to hear, Name… (the speaker picker, SpeakerChangePicker, for the voice
/// in all its meetings) and Skip. While Meeting Sync works on a naming the row shows the new name and its step; a
/// finished one shows as a banner above the list (feature: meetings.voice_naming_progress).
public struct VoicesToName: View {
  let voices: [VoiceInfo]
  let naming: NamingActivity
  let backend: SectionsBackend
  @Binding var sheet: NamingSheetTarget?
  /// A similar voice or its meeting from the progress sheet ("person:<id>", "meeting:<id>:people").
  let open: (String) -> Void
  /// The list again from the server (after Skip, and when a naming finished).
  let reload: () async -> Void
  /// A voice whose picker opens when the list appears (the captures).
  let pick: String?
  @State private var picking: VoiceInfo?
  @State private var player = AudioPlayer()
  /// The voice whose sample is being fetched.
  @State private var fetching: String?
  @State private var problem: String?

  public init(voices: [VoiceInfo], naming: NamingActivity, backend: SectionsBackend, sheet: Binding<NamingSheetTarget?>,
              open: @escaping (String) -> Void, reload: @escaping () async -> Void, pick: String? = nil) {
    self.voices = voices; self.naming = naming; self.backend = backend; _sheet = sheet; self.open = open; self.reload = reload
    self.pick = pick
  }

  /// Finished namings of voices from this list (their rows are gone): what changed. Running and failed ones show in
  /// their rows.
  private var finished: [NamingJob] { naming.shownVoiceWide.filter { $0.isDone || $0.isLost } }

  public var body: some View {
    VStack(spacing: 0) {
      if !finished.isEmpty {
        NamingBanners(naming: naming, jobs: finished) { sheet = NamingSheetTarget(id: $0) }
          .padding(.horizontal, 16).padding(.vertical, 12)
        Divider()
      }
      List {
        ForEach(voices) { row($0) }
      }
      #if os(iOS)
      .listStyle(.plain)
      #endif
      .overlay { if voices.isEmpty { ContentUnavailableView("All voices are named", systemImage: "checkmark.circle") } }
    }
    .navigationTitle("Voices to Name")
    .sheet(item: $picking) { v in picker(v) }
    .namingProgress(naming, sheet: $sheet, open: open)
    .alert("Can't play the sample", isPresented: Binding(get: { problem != nil }, set: { if !$0 { problem = nil } })) {
      Button("OK") { problem = nil }
    } message: { Text(problem ?? "") }
    .onChange(of: naming.revision) { _, _ in Task { await reload() } }
    .task {
      guard let pick, let v = voices.first(where: { $0.id == pick }) else { return }
      try? await Task.sleep(nanoseconds: 500_000_000)
      picking = v
    }
    .onDisappear { player.stop() }
  }

  private func row(_ v: VoiceInfo) -> some View {
    let change = naming.job(voice: v.id)
    let working = change?.isRunning == true
    return HStack(spacing: 12) {
      Badge(text: working ? PeopleBook.initials(change?.optimistic ?? "?") : "?", color: working ? Badge.color(v.id) : "#8E8E93", size: 36)
      VStack(alignment: .leading, spacing: 2) {
        // While it is being named: the new name, and Meeting Sync's step under it.
        Text(working ? change?.optimistic ?? v.label : v.label).font(.headline).lineLimit(1)
        if let change, change.isRunning || change.isFailed {
          NamingRowStatus(job: change) { sheet = NamingSheetTarget(id: change.id) }
        } else {
          Text(VoicesToName.subtitle(v)).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
          // Who it may be with the score, or only who where a narrow phone has no room for both.
          if let guess = VoicesToName.guess(v) {
            ViewThatFits(in: .horizontal) {
              Text(guess)
              if let name = VoicesToName.guess(v, score: false) { Text(name) }
            }
            .font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
          }
        }
      }
      Spacer(minLength: 4)
      hear(v)
      if let change, change.isFailed, change.canRetry {
        Button("Try Again") { naming.retry(change.id) }
      }
      // Nothing to ask while Meeting Sync works on it: the room goes to its step (cut to "Сравниваю…" beside the
      // disabled buttons at 900 pt: Looks run 44150251012, 53-naming-voices).
      if !working {
        Button("Name…") { picking = v }
          #if os(iOS)
          .buttonStyle(.bordered).controlSize(.small)
          #endif
          .accessibilityIdentifier("voices.name.\(v.id)")
        #if os(macOS)
        Button("Skip") { skip(v) }
        #endif
      }
    }
    .padding(.vertical, 6)
    #if os(iOS)
    // feature: people.voices.skip
    // The iPhone's row has room for one button: Skip is a swipe (and the row's menu), as Mail's archive.
    .swipeActions(edge: .trailing) {
      if !working { Button { skip(v) } label: { Label("Skip", systemImage: "forward") }.tint(.gray) }
    }
    .contextMenu {
      if !working {
        Button { picking = v } label: { Label("Name…", systemImage: "person.crop.circle.badge.plus") }
        Button { skip(v) } label: { Label("Skip", systemImage: "forward") }
      }
    }
    #endif
  }

  /// Play or stop the voice's sample; a spinner while it is fetched.
  // feature: people.voices.hear
  @ViewBuilder private func hear(_ v: VoiceInfo) -> some View {
    let on = player.clip == v.id && player.playing
    if fetching == v.id {
      ProgressView().controlSize(.small).frame(width: 28, height: 28)
    } else {
      Button { toggle(v) } label: {
        Image(systemName: on ? "stop.circle" : "play.circle").font(.title2).frame(width: 28, height: 28)
      }
      .buttonStyle(.borderless)
      .help(on ? "Stop" : "Hear this voice")
      .accessibilityLabel(on ? "Stop" : "Hear this voice")
      .accessibilityIdentifier("voices.hear.\(v.id)")
    }
  }

  private func toggle(_ v: VoiceInfo) {
    if player.clip == v.id && player.playing { player.pause(); return }
    if player.clip == v.id { player.play(from: 0); return }
    Task { await play(v) }
  }

  /// Meeting Sync's sample of the voice, fetched (and decoded) once, then played here.
  private func play(_ v: VoiceInfo) async {
    fetching = v.id
    defer { fetching = nil }
    guard let source = await backend.voiceSample(v.id) else { problem = String(localized: "This server has no sample of this voice."); return }
    do { player.playClip(try await VoiceClip.playable(source, key: v.id), key: v.id) }
    catch VoiceClip.Failure.notFound { problem = String(localized: "There's no sample of this voice yet.") }
    catch VoiceClip.Failure.unreadable { problem = String(localized: "The sample is in a format this device can't play.") }
    catch { problem = PlainReason.of(error) }
  }

  private func skip(_ v: VoiceInfo) {
    Task { try? await backend.skipVoice(v.id); await reload() }
  }

  /// "Who is Voice 7?" for the voice in all its meetings: its likely people first, a person found, a new name, or You.
  private func picker(_ v: VoiceInfo) -> some View {
    SpeakerChangePicker(speaker: VoicesToName.speaker(v), talk: String(localized: "Heard in \(v.meetings) meetings"),
                        search: { [backend] q in (try? await backend.searchPeople(q)) ?? [] },
                        play: { toggle(v) }, playing: player.clip == v.id && player.playing,
                        pick: { pick(v, $0) }, cancel: { picking = nil })
      #if os(macOS)
      .frame(width: 460, height: 580)
      #else
      .presentationDetents([.large])
      #endif
  }

  /// The choice, for the voice everywhere (`/v1/voices/<id>/name`): shown on the row at once, then its progress sheet.
  private func pick(_ v: VoiceInfo, _ choice: SpeakerChange.Choice) {
    picking = nil
    player.pause()
    guard let request = VoicesToName.request(voice: v.id, choice: choice) else { return }
    let id = naming.start(request, label: v.label, optimistic: SpeakerChange.shownAs(choice, speaker: 0))
    // Once the picker has gone (two sheets at once drop the second): the steps, as after a pick on the Mac's meeting page.
    Task {
      try? await Task.sleep(nanoseconds: 450_000_000)
      if naming.job(id) != nil { sheet = NamingSheetTarget(id: id) }
    }
  }

  /// A voice as the picker's speaker: unnamed, its top suggestion as the likely one.
  nonisolated static func speaker(_ v: VoiceInfo) -> MeetingDetail.Speaker {
    MeetingDetail.Speaker(voice: v)
  }

  /// The naming a choice makes for a voice heard in several meetings; nil for Someone Else / Unknown (an unnamed voice
  /// already is).
  nonisolated public static func request(voice: String, choice: SpeakerChange.Choice) -> NamingRequest? {
    switch choice {
    case .person(let id, let name): .nameVoice(voice: voice, name: name, personId: id.hasPrefix("p_") ? id : nil)
    case .me: .nameVoice(voice: voice, name: "me", personId: nil)
    case .newName(let n): .nameVoice(voice: voice, name: SpeakerChange.clean(n), personId: nil)
    case .unknown: nil
    }
  }

  /// "Heard in 3 meetings".
  nonisolated static func subtitle(_ v: VoiceInfo) -> String { String(localized: "Heard in \(v.meetings) meetings") }

  /// Who it may be, on a line of its own: "Maybe Ravi · 78%" (`score: false`: "Maybe Ravi").
  nonisolated static func guess(_ v: VoiceInfo, score: Bool = true) -> String? {
    guard let s = v.suggestions.first else { return nil }
    return String(localized: "Maybe \(s.name)") + (score ? s.score.map { " · \(Int(($0 * 100).rounded()))%" } ?? "" : "")
  }
}
