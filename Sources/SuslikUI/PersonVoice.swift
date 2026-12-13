import SwiftUI
import SuslikKit

/// What a voice is picked for, on a person page: joined with this one, told apart from it, or a sample moved to it.
public enum VoicePurpose: Hashable, Sendable {
  case merge, notSame
  case move(VoiceSample)

  var key: String {
    switch self {
    case .merge: "merge"
    case .notSame: "not"
    case .move(let s): "move:" + s.source
    }
  }
}

/// The sheet a person page's voice has open: who the voice is, or a voice to pick.
public enum PersonVoiceSheet: Identifiable, Hashable, Sendable {
  case name
  case pick(VoicePurpose)
  public var id: String {
    switch self {
    case .name: "name"
    case .pick(let p): "pick:" + p.key
    }
  }
}

/// A question before a change to a sample, or why a sample could not be played.
enum PersonVoiceAlert {
  case not(VoiceSample, name: String)
  case split(VoiceSample, name: String)
  case problem(String)
}

// feature: people.voices.samples
/// A person's voice on their page, on the Mac and the iPhone (Android's voice section of SusPersonController): what it
/// is built from, each sample to hear, open, say is not them, split off or move to another voice; the whole voice joined
/// with another ("Same Voice As…"), told apart from one ("Not the Same As…"), or named. Every change is a voice change
/// NamingActivity follows (the page's banners and progress sheet, `showSteps`); `open` takes "meeting:<id>" and
/// "person:<id>" as the app opens them.
@MainActor @Observable
public final class PersonVoiceModel {
  public let voice: String
  public let naming: NamingActivity
  let backend: SectionsBackend
  let open: (String) -> Void
  let showSteps: (String) -> Void
  let player: AudioPlayer

  public private(set) var detail: VoiceDetail?
  var sheet: PersonVoiceSheet?
  var alert: PersonVoiceAlert?
  /// The voices to pick from (nil while they load).
  var choices: [VoiceChoice]?
  var choicesProblem: String?
  /// The sample (by its source) or voice being fetched to play.
  var fetching: String?
  /// "Same Voice As…" under way: once done, the page of the voice that remains opens.
  @ObservationIgnored private var merging: String?

  public init(voice: String, naming: NamingActivity, backend: SectionsBackend, open: @escaping (String) -> Void,
              showSteps: @escaping (String) -> Void) {
    self.voice = voice; self.naming = naming; self.backend = backend; self.open = open; self.showSteps = showSteps
    self.player = AudioPlayer()
  }

  /// The voice again from Meeting Sync (what it had stays when that fails: a voice joined into another is gone).
  public func load() async {
    if let d = try? await backend.voiceDetail(voice) { detail = d }
  }

  var owner: Bool { detail?.voice.owner == true }

  /// A voice change finished somewhere: after "Same Voice As…" the voice that remains, else this one again.
  func changed() async {
    if let m = merging, let j = naming.job(m), !j.isRunning {
      merging = nil
      if j.isDone, let kept = j.person, kept != voice { open("person:\(kept)"); return }
    }
    await load()
  }

  // MARK: a sample

  func act(_ a: SampleAction, _ s: VoiceSample, name: String) {
    switch a {
    case .listen: toggle(s)
    case .openMeeting: if let j = s.job { open("meeting:\(j)") }
    case .notThem: alert = .not(s, name: name)
    case .split: alert = .split(s, name: name)
    case .move: pick(.move(s))
    }
  }

  // feature: people.voices.sample_not
  /// "Not <name>": a counter-example; voices like it are not matched to them again and that meeting's speaker is
  /// matched again.
  func notSample(_ s: VoiceSample, name: String) {
    start(.notSample(voice: voice, source: s.source), label: VoiceSamples.title(s), optimistic: name)
  }

  // feature: people.voices.sample_split
  /// Split off as a voice of its own, never joined back on its own.
  func split(_ s: VoiceSample, name: String) {
    start(.split(source: s.source, from: voice, into: nil), label: VoiceSamples.title(s), optimistic: name)
  }

  // MARK: the whole voice

  func pick(_ purpose: VoicePurpose) {
    choices = nil
    choicesProblem = nil
    sheet = .pick(purpose)
  }

  /// The voice picked, confirmed in the picker.
  func picked(_ c: VoiceChoice, for purpose: VoicePurpose, name: String) {
    sheet = nil
    switch purpose {
    // feature: people.voices.merge
    case .merge: merging = start(.merge(voice: voice, into: c.id), label: name, optimistic: VoiceSamples.name(c))
    // feature: people.voices.not_same
    case .notSame: start(.notVoice(voice: voice, person: c.id), label: VoiceSamples.name(c), optimistic: name)
    // feature: people.voices.sample_move
    case .move(let s): start(.split(source: s.source, from: voice, into: c.id), label: VoiceSamples.title(s), optimistic: VoiceSamples.name(c))
    }
  }

  /// Voices to pick: the ones that sound alike, you, everyone named.
  func loadChoices() async {
    guard choices == nil else { return }
    let similar = detail?.similar ?? []
    do {
      choices = VoiceSamples.choices(voice: voice, voices: try await backend.voices(), similar: similar)
    } catch {
      choicesProblem = PlainReason.of(error)
      choices = VoiceSamples.choices(voice: voice, voices: [], similar: similar)
    }
  }

  // feature: people.voices.person_name
  /// The voice as the speaker picker's speaker ("Who is Marcus?"): its suggestions as the likely ones.
  func speaker(name: String) -> MeetingDetail.Speaker? {
    guard var v = detail?.voice else { return nil }
    if !name.isEmpty { v.label = name }
    var s = MeetingDetail.Speaker(voice: v)
    s.person = voice
    return s
  }

  /// Who the voice is, in all its meetings.
  func named(_ choice: SpeakerChange.Choice, name: String) {
    sheet = nil
    player.pause()
    guard let request = VoicesToName.request(voice: voice, choice: choice) else { return }
    start(request, label: name, optimistic: SpeakerChange.shownAs(choice, speaker: 0))
  }

  /// Started at once (the banner, and the page's rows as it goes), then its steps once the sheet has gone.
  @discardableResult private func start(_ request: NamingRequest, label: String, optimistic: String) -> String {
    let id = naming.start(request, label: label, optimistic: optimistic)
    Task {
      try? await Task.sleep(nanoseconds: 450_000_000)
      if naming.job(id) != nil { showSteps(id) }
    }
    return id
  }

  // MARK: hearing it

  private enum Clip: Sendable {
    case speaker(recording: String, speaker: Int)
    case voice
  }

  func isPlaying(_ key: String) -> Bool { player.clip == key && player.playing }

  /// That speaker in that meeting, as Meeting Sync stitches their clips. feature: people.voices.samples
  func toggle(_ s: VoiceSample) {
    guard let job = s.job, let n = s.speaker else { return }
    toggle(key: s.source, .speaker(recording: job, speaker: n))
  }

  /// The whole voice (a few of its clips). feature: people.voices.hear
  func toggleVoice() { toggle(key: voice, .voice) }

  private func toggle(key: String, _ clip: Clip) {
    if isPlaying(key) { player.pause(); return }
    if player.clip == key { player.play(from: 0); return }
    Task { await play(key: key, clip) }
  }

  private func play(key: String, _ clip: Clip) async {
    fetching = key
    defer { fetching = nil }
    let source: AudioSource?
    switch clip {
    case .speaker(let r, let n): source = await backend.speakerSample(recording: r, speaker: n)
    case .voice: source = await backend.voiceSample(voice)
    }
    guard let source else { alert = .problem(String(localized: "This server has no sample of this voice.")); return }
    do { player.playClip(try await VoiceClip.playable(source, key: key), key: key) }
    catch VoiceClip.Failure.notFound { alert = .problem(String(localized: "There's no sample of this voice yet.")) }
    catch VoiceClip.Failure.unreadable { alert = .problem(String(localized: "The sample is in a format this device can't play.")) }
    catch { alert = .problem(PlainReason.of(error)) }
  }
}

// feature: people.voices.samples, people.voices.merge, people.voices.not_same, people.voices.person_name
/// The voice on a person's page: on the Mac a titled part of the page, on the iPhone sections of its list. Its sheets
/// and questions are the page's (`personVoiceSheets`): a sheet on a list row goes when the row scrolls away.
public struct PersonVoiceSection: View {
  let model: PersonVoiceModel
  let name: String
  /// A person in the registry: their voice can be someone else's ("This Voice Is Someone Else…"); else it is named.
  let registered: Bool
  @State private var all = false

  /// Samples listed before "Show All".
  static let first = 6

  public init(model: PersonVoiceModel, name: String, registered: Bool) {
    self.model = model; self.name = name; self.registered = registered
  }

  public var body: some View {
    if let d = model.detail {
      #if os(macOS)
      InspectorSection("Voice") {
        VStack(alignment: .leading, spacing: 8) {
          voiceRow(d)
          if !d.samples.isEmpty {
            Text("Built From").font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.top, 4)
            VStack(spacing: 0) {
              ForEach(Array(shown(d).enumerated()), id: \.element.id) { i, s in
                if i > 0 { Divider().padding(.leading, 48) }
                sampleRow(s, d, index: i).padding(.horizontal, 10).padding(.vertical, 6)
              }
            }
            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.primary.opacity(0.04)))
            .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
            more(d)
          }
          ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons(d) }
            VStack(alignment: .leading, spacing: 6) { buttons(d) }
          }
          .padding(.top, 4)
          Text(hint(d)).font(.caption).foregroundStyle(.tertiary).fixedSize(horizontal: false, vertical: true)
        }
      }
      #else
      Section {
        voiceRow(d)
        ForEach(Array(shown(d).enumerated()), id: \.element.id) { i, s in sampleRow(s, d, index: i) }
        more(d)
      } header: {
        Text("Voice")
      } footer: {
        Text(hint(d))
      }
      Section { buttons(d) }
      #endif
    }
  }

  private func shown(_ d: VoiceDetail) -> [VoiceSample] { all ? d.samples : Array(d.samples.prefix(Self.first)) }

  @ViewBuilder private func more(_ d: VoiceDetail) -> some View {
    if !all, d.samples.count > Self.first {
      Button("Show All \(d.samples.count)") { all = true }
        .linkButton()
        .accessibilityIdentifier("person.voice.all")
    }
  }

  /// The whole voice: a few of its clips to hear, and where it was heard.
  private func voiceRow(_ d: VoiceDetail) -> some View {
    HStack(spacing: 10) {
      play(key: model.voice) { model.toggleVoice() }
      VStack(alignment: .leading, spacing: 2) {
        if d.voice.owner { Text("Your Voice") } else { Text("Their Voice") }
        Text(VoicesToName.subtitle(d.voice)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
      Spacer(minLength: 4)
    }
  }

  private func sampleRow(_ s: VoiceSample, _ d: VoiceDetail, index: Int) -> some View {
    let actions = VoiceSamples.actions(s, inVoiceprint: d.inVoiceprint)
    let caption = VoiceSamples.caption(s)
    return HStack(spacing: 10) {
      if actions.contains(.listen) {
        play(key: s.source) { model.toggle(s) }
      } else {
        // A voice note: nothing of it to hear here.
        Image(systemName: "waveform").font(.title3).foregroundStyle(.secondary).frame(width: 28, height: 28)
      }
      VStack(alignment: .leading, spacing: 2) {
        Text(VoiceSamples.title(s)).lineLimit(1)
        if !caption.isEmpty { Text(caption).font(.caption).foregroundStyle(.secondary).monospacedDigit().lineLimit(1) }
      }
      Spacer(minLength: 4)
      Menu { menu(s, actions) } label: { Image(systemName: "ellipsis.circle") }
        #if os(macOS)
        .menuStyle(.borderlessButton)
        #endif
        .menuIndicator(.hidden).fixedSize()
        .help("Listen, open the meeting, or fix this recording")
        .accessibilityLabel("Actions")
        .accessibilityIdentifier("person.voice.sample.\(index)")
    }
    .contentShape(Rectangle())
    .contextMenu { menu(s, actions) }
  }

  // feature: people.voices.sample_not, people.voices.sample_split, people.voices.sample_move
  @ViewBuilder private func menu(_ s: VoiceSample, _ actions: [SampleAction]) -> some View {
    ForEach(actions, id: \.self) { a in
      Button(role: a == .notThem ? ButtonRole.destructive : nil) { model.act(a, s, name: name) } label: {
        Label(title(a, s), systemImage: symbol(a, s))
      }
    }
  }

  private func title(_ a: SampleAction, _ s: VoiceSample) -> String {
    switch a {
    case .listen: model.isPlaying(s.source) ? String(localized: "Stop") : String(localized: "Listen")
    case .openMeeting: String(localized: "Open the Meeting")
    case .notThem: model.owner ? String(localized: "Not Me") : String(localized: "Not \(name)")
    case .split: String(localized: "Split Off as a New Voice")
    case .move: String(localized: "Move to Another Voice…")
    }
  }

  private func symbol(_ a: SampleAction, _ s: VoiceSample) -> String {
    switch a {
    case .listen: model.isPlaying(s.source) ? "stop.circle" : "play.circle"
    case .openMeeting: "waveform"
    case .notThem: "person.crop.circle.badge.xmark"
    case .split: "scissors"
    case .move: "arrow.right"
    }
  }

  /// Same Voice As…, Not the Same As…, and who the voice is (not for your own).
  @ViewBuilder private func buttons(_ d: VoiceDetail) -> some View {
    Button { model.pick(.merge) } label: { Label("Same Voice As…", systemImage: "arrow.triangle.merge") }
      .accessibilityIdentifier("person.voice.merge")
    Button { model.pick(.notSame) } label: { Label("Not the Same As…", systemImage: "minus.circle") }
      .accessibilityIdentifier("person.voice.notSame")
    if !d.voice.owner {
      Button { model.sheet = .name } label: {
        if registered {
          Label("This Voice Is Someone Else…", systemImage: "person.crop.circle.badge.questionmark")
        } else {
          Label("Name This Voice…", systemImage: "person.crop.circle.badge.questionmark")
        }
      }
      .accessibilityIdentifier("person.voice.name")
    }
  }

  private func hint(_ d: VoiceDetail) -> String {
    let who = d.voice.owner ? String(localized: "you") : name
    return String(localized: "Use a recording's menu to hear it, to say it isn't \(who), or to split it off.")
  }

  /// Play or stop; a spinner while it is fetched.
  @ViewBuilder private func play(key: String, _ action: @escaping () -> Void) -> some View {
    if model.fetching == key {
      ProgressView().controlSize(.small).frame(width: 28, height: 28)
    } else {
      let on = model.isPlaying(key)
      Button(action: action) {
        Image(systemName: on ? "stop.circle" : "play.circle").font(.title2).frame(width: 28, height: 28)
      }
      .buttonStyle(.borderless)
      .help(on ? "Stop" : "Listen")
      .accessibilityLabel(on ? "Stop" : "Listen")
    }
  }
}

extension View {
  /// A person page's voice sheets and questions (attached to the page, not the voice's rows).
  public func personVoiceSheets(_ model: PersonVoiceModel?, name: String) -> some View {
    modifier(PersonVoiceSheets(model: model, name: name))
  }
}

struct PersonVoiceSheets: ViewModifier {
  let model: PersonVoiceModel?
  let name: String

  func body(content: Content) -> some View {
    content
      .sheet(item: Binding(get: { model?.sheet }, set: { model?.sheet = $0 })) { s in
        if let model { PersonVoiceSheetView(model: model, sheet: s, name: name) }
      }
      .alert(title(model?.alert), isPresented: Binding(get: { model?.alert != nil }, set: { if !$0 { model?.alert = nil } }),
             presenting: model?.alert) { a in
        actions(a)
      } message: { a in
        Text(message(a))
      }
      // A change finished (here or anywhere): the voice as it is now.
      .onChange(of: model?.naming.revision ?? -1) { _, _ in
        if let model { Task { await model.changed() } }
      }
      .onDisappear { model?.player.stop() }
  }

  private func who(_ name: String) -> String { model?.owner == true ? String(localized: "you") : name }

  private func title(_ a: PersonVoiceAlert?) -> String {
    switch a {
    case .not(_, let name)?: model?.owner == true ? String(localized: "Not you?") : String(localized: "Not \(name)?")
    case .split(_, let name)?: String(localized: "Split off from \(who(name))?")
    case .problem?: String(localized: "Can't play the sample")
    case nil: ""
    }
  }

  private func message(_ a: PersonVoiceAlert) -> String {
    switch a {
    case .not: String(localized: "Voices like it won't be matched to them again, and that meeting's speaker is matched again.")
    case .split: String(localized: "This recording becomes a voice of its own and is never joined back on its own.")
    case .problem(let why): why
    }
  }

  @ViewBuilder private func actions(_ a: PersonVoiceAlert) -> some View {
    switch a {
    case .not(let s, let name):
      Button(model?.owner == true ? String(localized: "Not Me") : String(localized: "Not \(name)"), role: .destructive) {
        model?.notSample(s, name: name)
      }
      Button("Cancel", role: .cancel) {}
    case .split(let s, let name):
      Button("Split Off") { model?.split(s, name: name) }
      Button("Cancel", role: .cancel) {}
    case .problem:
      Button("OK", role: .cancel) {}
    }
  }
}

/// The voice's open sheet: the speaker picker for who it is, or a voice to pick.
struct PersonVoiceSheetView: View {
  let model: PersonVoiceModel
  let sheet: PersonVoiceSheet
  let name: String

  var body: some View {
    switch sheet {
    case .name:
      if let s = model.speaker(name: name), let d = model.detail {
        SpeakerChangePicker(speaker: s, talk: VoicesToName.subtitle(d.voice),
                            search: { [backend = model.backend] q in (try? await backend.searchPeople(q)) ?? [] },
                            play: { model.toggleVoice() }, playing: model.isPlaying(model.voice),
                            pick: { model.named($0, name: name) }, cancel: { model.sheet = nil })
          #if os(macOS)
          .frame(width: 460, height: 580)
          #else
          .presentationDetents([.large])
          #endif
      }
    case .pick(let purpose):
      VoicePickerSheet(model: model, purpose: purpose, name: name)
    }
  }
}

/// A voice to join this one with, tell apart from it, or move a sample to (Android's SusVoicePickerController): the
/// ones that sound alike first, then you and everyone named; the pick is confirmed before anything changes.
struct VoicePickerSheet: View {
  let model: PersonVoiceModel
  let purpose: VoicePurpose
  let name: String
  @State private var chosen: VoiceChoice?

  private var title: String {
    switch purpose {
    case .merge: String(localized: "Same Voice As…")
    case .notSame: String(localized: "Not the Same As…")
    case .move: String(localized: "Move To…")
    }
  }

  private var hint: String {
    switch purpose {
    case .merge: String(localized: "\(name) and the voice you pick become one: recordings, meetings and names together.")
    case .notSame: String(localized: "They will never be joined or suggested as one person again.")
    case .move(let s): String(localized: "“\(VoiceSamples.title(s))” leaves \(name)'s voice and joins the one you pick.")
    }
  }

  private func question(_ c: VoiceChoice) -> String {
    let who = VoiceSamples.name(c)
    switch purpose {
    case .merge: return String(localized: "Same voice as \(who)?")
    case .notSame: return String(localized: "Not the same as \(who)?")
    case .move: return String(localized: "Move to \(who)?")
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      #if os(iOS)
      HStack {
        Button("Cancel", role: .cancel) { model.sheet = nil }
        Spacer()
      }
      .padding(.horizontal, 20).padding(.top, 14)
      #endif
      VStack(alignment: .leading, spacing: 4) {
        Text(title).font(.title3.weight(.semibold))
        Text(hint).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
      .padding(.horizontal, 20).padding(.top, 20).padding(.bottom, 12)
      list
      #if os(macOS)
      Divider()
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { model.sheet = nil }.keyboardShortcut(.cancelAction)
      }
      .padding(.horizontal, 20).padding(.vertical, 12)
      #endif
    }
    #if os(macOS)
    .frame(width: 460, height: 520)
    #else
    .presentationDetents([.medium, .large])
    #endif
    .task { await model.loadChoices() }
    .alert(chosen.map { question($0) } ?? "", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }),
           presenting: chosen) { c in
      Button("Yes") { model.picked(c, for: purpose, name: name) }
      Button("Cancel", role: .cancel) {}
    }
  }

  @ViewBuilder private var list: some View {
    let all = model.choices ?? []
    let alike = all.filter { $0.similarity != nil }
    let rest = all.filter { $0.similarity == nil }
    #if os(macOS)
    ScrollView {
      VStack(alignment: .leading, spacing: 0) {
        group("Sounds Alike", alike)
        group("Everyone", rest)
        status.padding(.horizontal, 20)
      }
      .padding(.bottom, 12)
    }
    #else
    List {
      if !alike.isEmpty { Section("Sounds Alike") { ForEach(alike) { row($0) } } }
      if !rest.isEmpty { Section("Everyone") { ForEach(rest) { row($0) } } }
      status
    }
    .listStyle(.insetGrouped)
    #endif
  }

  #if os(macOS)
  @ViewBuilder private func group(_ title: LocalizedStringKey, _ rows: [VoiceChoice]) -> some View {
    if !rows.isEmpty {
      Text(title).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 6)
      ForEach(Array(rows.enumerated()), id: \.element.id) { i, c in
        if i > 0 { Divider().padding(.leading, 62).padding(.trailing, 20) }
        row(c).padding(.horizontal, 20).padding(.vertical, 3)
      }
    }
  }
  #endif

  @ViewBuilder private var status: some View {
    if model.choices == nil {
      ProgressView().frame(maxWidth: .infinity).padding(.vertical, 12)
    } else if let p = model.choicesProblem {
      Text(p).foregroundStyle(.secondary).padding(.vertical, 8)
    } else if model.choices?.isEmpty == true {
      Text("No other voices yet").foregroundStyle(.secondary).padding(.vertical, 8)
    }
  }

  private func row(_ c: VoiceChoice) -> some View {
    let sub = VoiceSamples.subtitle(c)
    return Button { chosen = c } label: {
      HStack(spacing: 10) {
        Badge(text: c.owner ? String(localized: "You").prefix(1).uppercased() : c.named ? PeopleBook.initials(c.label) : "?",
              color: c.named || c.owner ? Badge.color(c.id) : "#8E8E93", size: 32)
        VStack(alignment: .leading, spacing: 1) {
          Text(VoiceSamples.name(c)).foregroundStyle(.primary).lineLimit(1)
          if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
        }
        Spacer(minLength: 4)
      }
      .padding(.vertical, 3)
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityIdentifier("voice.pick.\(c.id)")
  }
}
