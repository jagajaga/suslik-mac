import Foundation
import Observation

/// A voice change Meeting Sync works through after a name is picked (or a "not them", two voices joined, a sample split
/// off): `POST …?async=true` answers 202 with it at once, `GET /api/v1/meetings/v1/voices/tasks/<id>` shows it as it is
/// now (meeting-sync `voice_tasks.py`; the gateway adds `asked`). Steps in order: saving → learning (N samples) →
/// searching (k of N other voices compared) → relabelling (k of K meetings). `matches` are voices that sound alike:
/// "suggested" ones are never applied by the server, "merged" ones it joined on its own.
public struct VoiceTask: Hashable, Sendable {
  public enum Status: String, Sendable { case running, done, failed }
  public enum StepState: String, Sendable { case pending, running, done, skipped, failed }

  public struct Step: Hashable, Sendable {
    public var key: String
    public var state: StepState
    public var done: Int
    public var total: Int
    public init(key: String, state: StepState, done: Int = 0, total: Int = 0) { self.key = key; self.state = state; self.done = done; self.total = total }
  }

  /// A meeting a matched voice speaks in.
  public struct Meeting: Hashable, Sendable {
    public var id: String
    public var title: String?
    public var date: Date?
  }

  public struct Match: Hashable, Sendable, Identifiable {
    public var id: String
    public var label: String
    public var named: Bool
    public var owner: Bool
    /// 0…1; nil for a voice joined on its own.
    public var score: Double?
    /// Joined into this voice by Meeting Sync itself (else only suggested: nothing changed).
    public var merged: Bool
    public var meetings: Int?
    public var recordings: [Meeting]
  }

  /// The synchronous answer, once done: `{speaker, person, name, relabelled}` for a speaker,
  /// `{person, name, meetings, merged_into, relabelled}` for a voice.
  public struct Outcome: Hashable, Sendable {
    public var speaker: Int?
    public var person: String?
    public var name: String?
    public var relabelled: Int?
    public var meetings: Int?
    public var mergedInto: String?
  }

  /// What was asked, as the gateway saw the request: the meeting and speaker (nil for a voice-wide change), the voice,
  /// the person picked, the name typed. Stays the same while the task's own `voice` follows merges.
  public struct Asked: Hashable, Sendable {
    public var action: String?
    public var recording: String?
    public var speaker: Int?
    public var voice: String?
    public var person: String?
    public var name: String?
    public var at: Date?
  }

  public static let stepKeys = ["saving", "learning", "searching", "relabelling"]

  public var id: String
  public var kind: String
  public var voice: String?
  public var name: String?
  public var status: Status
  public var error: String?
  /// All four, in order (a step the server did not send is pending).
  public var steps: [Step]
  public var matches: [Match]
  public var result: Outcome?
  public var asked: Asked?
  public var started: Date?
  public var updated: Date?

  public init(id: String, kind: String = "name", voice: String? = nil, name: String? = nil, status: Status = .running, error: String? = nil,
              steps: [Step] = [], matches: [Match] = [], result: Outcome? = nil, asked: Asked? = nil, started: Date? = nil, updated: Date? = nil) {
    self.id = id; self.kind = kind; self.voice = voice; self.name = name; self.status = status; self.error = error
    self.steps = VoiceTask.stepKeys.map { k in steps.first { $0.key == k } ?? Step(key: k, state: .pending) }
    self.matches = matches; self.result = result; self.asked = asked; self.started = started; self.updated = updated
  }

  init(_ j: J) {
    let raw = j["steps"].array
    let steps = VoiceTask.stepKeys.map { k -> Step in
      let s = raw.first { $0["key"].str == k } ?? J(nil)
      return Step(key: k, state: StepState(rawValue: s["state"].str ?? "") ?? .pending, done: max(0, s["done"].int ?? 0), total: max(0, s["total"].int ?? 0))
    }
    let matches = j["matches"].array.compactMap { m -> Match? in
      guard let id = m["id"].str else { return nil }
      return Match(id: id, label: m["label"].str ?? id, named: m["named"].bool ?? false, owner: m["owner"].bool ?? false, score: m["score"].double,
                   merged: m["state"].str == "merged", meetings: m["meetings"].int,
                   recordings: m["recordings"].array.compactMap { r in
                     r["id"].str.map { Meeting(id: $0, title: r["title"].str, date: MeetingDetail.time(r["date"].str)) }
                   })
    }
    let r = j["result"]
    let result = r.object.isEmpty ? nil : Outcome(speaker: r["speaker"].int, person: r["person"].str, name: r["name"].str, relabelled: r["relabelled"].int,
                                                  meetings: r["meetings"].int, mergedInto: r["merged_into"].str)
    let a = j["asked"]
    let asked = a.object.isEmpty ? nil : Asked(action: a["action"].str, recording: a["recording"].str, speaker: a["speaker"].int, voice: a["voice"].str,
                                               person: a["person"].str, name: a["name"].str, at: VoiceTask.date(a["at"]))
    self.init(id: j["id"].string, kind: j["kind"].str ?? "name", voice: j["voice"].str, name: j["name"].str,
              status: Status(rawValue: j["status"].str ?? "") ?? .running, error: j["error"].str, steps: steps, matches: matches, result: result,
              asked: asked, started: VoiceTask.date(j["started_at"]), updated: VoiceTask.date(j["updated_at"]))
  }

  /// A change's answer: the task (202), or, from a server that does the change at once, its result (done).
  static func answer(_ j: J) -> VoiceTask {
    if j["id"].str != nil, j["status"].str != nil { return VoiceTask(j) }
    return VoiceTask(J(["id": "", "status": "done", "result": j.v ?? [String: Any]()] as [String: Any]))
  }

  public static func parse(_ data: Data) throws -> VoiceTask { VoiceTask(try J.parse(data)) }
  public static func parseList(_ data: Data) throws -> [VoiceTask] { try J.parse(data)["tasks"].array.map(VoiceTask.init) }

  /// Seconds (or milliseconds) since 1970, as the server sends them (the meetings service's `started_at`/`updated_at`,
  /// voice_tasks.py; the gateway's `asked.at`, voice-tasks.js), or an ISO time with "Z" or an offset. A time without
  /// one names no instant and is not guessed in this device's zone.
  static func date(_ j: J) -> Date? {
    if let n = j.double, !(j.v is String) { return Date(timeIntervalSince1970: n > 1e11 ? n / 1000 : n) }
    if let s = j.str { return When.instant(s) }
    return nil
  }

  public var finished: Bool { status != .running }
  public func step(_ key: String) -> Step? { steps.first { $0.key == key } }
  /// The step at work now: the running one, else (between two) the next pending one.
  public var current: Step? {
    guard status == .running else { return nil }
    return steps.first { $0.state == .running } ?? steps.first { $0.state == .pending }
  }
  public var merged: [Match] { matches.filter(\.merged) }
  public var suggested: [Match] { matches.filter { !$0.merged } }
  /// Other voices compared with this one (the searching step's N), when it ran.
  public var compared: Int? { step("searching").flatMap { $0.state == .done && $0.total > 0 ? $0.total : nil } }
  /// Meetings whose transcripts were brought up to date.
  public var meetingsUpdated: Int? {
    if let r = result?.relabelled { return r }
    return step("relabelling").flatMap { $0.state == .done ? $0.total : nil }
  }
}

/// A voice change asked of Meeting Sync, with `?async=true`.
public enum NamingRequest: Hashable, Sendable, Codable {
  /// Speaker `speaker` of a recording is a person picked (`personId`), a new person (a name alone), or "me".
  case nameSpeaker(recording: String, speaker: Int, name: String, personId: String?)
  /// "Not <name>": that speaker is not this person ("me" for the owner). Also the Undo of a speaker naming.
  case notSpeaker(recording: String, speaker: Int, person: String)
  /// A voice from Voices to Name, in all its meetings.
  case nameVoice(voice: String, name: String, personId: String?)
  /// A similar voice is not this person.
  case notVoice(voice: String, person: String)
  /// A similar voice is the same person: joined into `into`.
  case merge(voice: String, into: String)
  /// Something another device asked that this Mac does not ask itself: followed, never sent.
  case other(kind: String, voice: String?)
  /// One sample of a voice ("meeting:<job>:<n>", "lines:<job>:<n>", a voice note) is not that person (a person page's
  /// "Not <name>"). feature: people.voices.sample_not
  case notSample(voice: String, source: String)
  /// A sample split off voice `from` as a new voice; with `into`, then joined into that voice (moved).
  /// Backs the screen feature people.voices.sample_split, people.voices.sample_move.
  case split(source: String, from: String, into: String?)

  public enum Action: String, Sendable { case name, not, merge, other }

  public var action: Action {
    switch self {
    case .nameSpeaker, .nameVoice: .name
    case .notSpeaker, .notVoice, .notSample: .not
    case .merge: .merge
    case .other, .split: .other
    }
  }

  public var recording: String? {
    switch self {
    case .nameSpeaker(let r, _, _, _), .notSpeaker(let r, _, _): r
    default: nil
    }
  }

  public var speaker: Int? {
    switch self {
    case .nameSpeaker(_, let s, _, _), .notSpeaker(_, let s, _): s
    default: nil
    }
  }

  public var voice: String? {
    switch self {
    case .nameVoice(let v, _, _), .notVoice(let v, _), .merge(let v, _), .notSample(let v, _): v
    case .other(_, let v): v
    case .split(_, let from, _): from
    default: nil
    }
  }

  /// The name typed or picked ("me" for the owner).
  public var name: String? {
    switch self {
    case .nameSpeaker(_, _, let n, _), .nameVoice(_, let n, _): n
    default: nil
    }
  }

  /// The person picked (naming), told apart (not), or joined into (merge).
  public var person: String? {
    switch self {
    case .nameSpeaker(_, _, _, let p), .nameVoice(_, _, let p): p
    case .notSpeaker(_, _, let p), .notVoice(_, let p): p
    case .merge(_, let into): into
    case .notSample(let v, _): v
    case .split(_, _, let into): into
    case .other: nil
    }
  }

  /// The route under the gateway and the JSON body; nil for what this Mac never sends.
  public var post: (path: String, body: [String: String])? {
    let base = "api/v1/meetings/v1/"
    switch self {
    case .nameSpeaker(let r, let s, let n, let p):
      return (base + "recordings/\(Self.seg(r))/speakers/\(s)/name", p.map { ["name": n, "person_id": $0] } ?? ["name": n])
    case .notSpeaker(let r, let s, let p): return (base + "recordings/\(Self.seg(r))/speakers/\(s)/not", ["person": p])
    case .nameVoice(let v, let n, let p): return (base + "voices/\(Self.seg(v))/name", p.map { ["name": n, "person_id": $0] } ?? ["name": n])
    case .notVoice(let v, let p): return (base + "voices/\(Self.seg(v))/not", ["person": p])
    case .merge(let v, let into): return (base + "voices/\(Self.seg(v))/merge", ["into": into])
    case .notSample(let v, let s): return (base + "voices/\(Self.seg(v))/samples/\(Self.seg(s))/not", [:])
    case .split(let s, _, _): return (base + "voices/split", ["source": s])
    case .other: return nil
    }
  }

  static func seg(_ s: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/?#")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
  }

  /// What another device (or this Mac before a restart) asked, from the task the server keeps.
  static func adopted(_ t: VoiceTask) -> NamingRequest {
    let a = t.asked
    let action = a?.action ?? t.kind
    let name = a?.name ?? t.name ?? ""
    if let r = a?.recording, let s = a?.speaker {
      if action == "name" { return .nameSpeaker(recording: r, speaker: s, name: name, personId: a?.person) }
      if action == "not" { return .notSpeaker(recording: r, speaker: s, person: a?.person ?? "") }
    }
    let voice = a?.voice ?? t.voice
    switch action {
    case "name": if let voice { return .nameVoice(voice: voice, name: name, personId: a?.person) }
    case "not": if let voice { return .notVoice(voice: voice, person: a?.person ?? "") }
    case "merge": if let voice { return .merge(voice: voice, into: a?.person ?? "") }
    default: break
    }
    return .other(kind: t.kind, voice: voice)
  }
}

/// What the naming activity asks of the server (SectionsBackend has it; tests have their own).
public protocol NamingBackend: Sendable {
  /// The change's task (202), or a done one when the server did it at once.
  func startNaming(_ request: NamingRequest) async throws -> VoiceTask
  /// The task as it is now; a GatewayError 404 when Meeting Sync has forgotten it (a restart, or an hour passed).
  func voiceTask(_ id: String) async throws -> VoiceTask
  /// Recent tasks, newest first.
  func voiceTasks() async throws -> [VoiceTask]
}

/// One change followed by this Mac: what was asked, for which row, and the task as last seen.
public struct NamingJob: Identifiable, Hashable, Sendable {
  public enum Lost: Hashable, Sendable {
    /// Meeting Sync answered 404: it restarted or the task is over an hour old.
    case forgotten
    /// Still running after `NamingPolicy.giveUp`.
    case tooLong
  }
  public enum Phase: Hashable, Sendable { case starting, running, done, failed(String), lost(Lost) }
  /// The owner's answer about a similar voice, on this Mac.
  public enum Answer: Hashable, Sendable { case sending(same: Bool), same, not, failed(same: Bool) }

  public let id: String
  public var request: NamingRequest
  /// What the row was called before ("Speaker 2", "Voice 7"): shown again when it fails.
  public var label: String
  /// What the row shows while Meeting Sync works ("Jan Novak"; "Speaker 2" for a "not").
  public var optimistic: String
  public var task: VoiceTask?
  public var phase: Phase
  public var started: Date
  public var finished: Date?
  public var answers: [String: Answer] = [:]
  public var dismissed = false
  /// Found on the server (another device, or this Mac before a restart), not started here.
  public var adopted = false

  public init(id: String = UUID().uuidString, request: NamingRequest, label: String, optimistic: String, task: VoiceTask? = nil,
              phase: Phase = .starting, started: Date = Date(), finished: Date? = nil) {
    self.id = id; self.request = request; self.label = label; self.optimistic = optimistic; self.task = task; self.phase = phase
    self.started = started; self.finished = finished
  }

  public var isRunning: Bool { phase == .starting || phase == .running }
  public var isDone: Bool { phase == .done }
  public var isFailed: Bool { if case .failed = phase { true } else { false } }
  public var isLost: Bool { if case .lost = phase { true } else { false } }
  public var action: NamingRequest.Action { request.action }
  public var recording: String? { request.recording ?? task?.asked?.recording }
  public var speaker: Int? { request.speaker ?? task?.asked?.speaker }
  /// The voices this change is about: the one asked, the task's (it follows merges), the one it ended as.
  public var voices: Set<String> {
    Set([request.voice, task?.asked?.voice, task?.voice, task?.result?.person].compactMap { $0 })
  }
  /// The person the change ends with (a merge's target), for a similar voice's Same Person / Not Them.
  public var person: String? { task?.result?.person ?? task?.voice ?? request.voice ?? request.person }
  public var isMe: Bool { request.name == "me" }
  /// "Someone Else / Unknown" on a meeting's speaker (an empty name): it goes back to an unnamed voice.
  public var isUnknown: Bool { if case .nameSpeaker(_, _, let n, _) = request { n.isEmpty } else { false } }
  /// The name it was given: Meeting Sync's once done, else what was picked.
  public var who: String {
    if isUnknown { return optimistic }
    if let n = task?.result?.name, !isMe { return n }
    if isMe { return String(localized: "You") }
    return request.name ?? task?.name ?? optimistic
  }
  /// Similar voices the owner has not answered yet.
  public var unanswered: [VoiceTask.Match] {
    (task?.suggested ?? []).filter { m in
      switch answers[m.id] { case .same?, .not?: false; default: true }
    }
  }
  public var canRetry: Bool { (isFailed || isLost) && request.post != nil }
  public var canUndo: Bool {
    if isDone, case .nameSpeaker = request, person != nil, !isUnknown { return true }
    return false
  }

  /// Whether it is about this row of a meeting's People tab.
  public func isFor(recording: String, speaker: Int, voice: String?) -> Bool {
    if let r = self.recording, let s = self.speaker { return r == recording && s == speaker }
    return voice.map { voices.contains($0) } ?? false
  }
}

/// How often a running task is asked about, and when to stop.
public enum NamingPolicy {
  /// Ten minutes: a naming takes 6–30 s; after this the Mac says it lost track.
  public static let giveUp: Double = 600
  /// Once a second for the first half minute, then less often.
  public static func delay(after elapsed: Double) -> Double { elapsed < 30 ? 1 : elapsed < 120 ? 3 : 5 }
  /// A finished change's confirmation stays this long (one with similar voices to review, or a failure, until closed).
  public static let autoHide: Double = 20
}

/// Every voice change this Mac follows, app-wide: started here (the naming sheet, Voices to Name, Not <name>, Undo) or
/// picked up from the server (`adopt`, on launch and when Meetings or People open). Rows, banners and the sidebar's
/// activity read it; pages reload what they show when `revision` changes.
@MainActor @Observable
public final class NamingActivity {
  public private(set) var jobs: [NamingJob] = []
  /// Bumped whenever the server's data changed (a change finished, was lost, a similar voice was joined).
  public private(set) var revision = 0

  @ObservationIgnored private let backend: any NamingBackend
  @ObservationIgnored private let now: @Sendable () -> Date
  @ObservationIgnored private let sleep: @Sendable (Double) async -> Void
  @ObservationIgnored private let autoHide: Double?
  @ObservationIgnored private let memory: NamingMemory?
  @ObservationIgnored private var following: Set<String> = []
  @ObservationIgnored private var lastAdopt: Date?

  /// `defaults`: where the tasks started here are remembered across a restart (nil: nowhere). `autoHide` nil: finished
  /// confirmations stay until dismissed (tests).
  public init(backend: any NamingBackend, defaults: UserDefaults? = nil, autoHide: Double? = NamingPolicy.autoHide,
              now: @escaping @Sendable () -> Date = { Date() },
              sleep: @escaping @Sendable (Double) async -> Void = { try? await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
    self.backend = backend
    self.now = now
    self.sleep = sleep
    self.autoHide = autoHide
    self.memory = defaults.map { NamingMemory($0, now: now) }
  }

  public func job(_ id: String) -> NamingJob? { jobs.first { $0.id == id } }
  public var running: [NamingJob] { jobs.filter(\.isRunning) }
  /// The newest change shown for a meeting's speaker (running, or finished and not closed).
  public func job(recording: String, speaker: Int, voice: String?) -> NamingJob? {
    jobs.last { !$0.dismissed && $0.isFor(recording: recording, speaker: speaker, voice: voice) }
  }
  /// The newest change shown for a voice (Voices to Name).
  public func job(voice: String) -> NamingJob? { jobs.last { !$0.dismissed && $0.voices.contains(voice) } }
  /// The changes a meeting page shows above its tabs: its speakers', and voice-wide ones of its voices.
  public func shown(recording: String, voices: Set<String>) -> [NamingJob] {
    jobs.filter { !$0.dismissed && $0.action != .merge && ($0.recording == recording || ($0.recording == nil && !$0.voices.isDisjoint(with: voices))) }
  }
  /// The changes a person's page shows: about their voices, or naming them.
  public func shown(person: String, voices: Set<String>) -> [NamingJob] {
    let mine = voices.union([person])
    return jobs.filter { j in
      // A merge shows when it was asked here (Same Voice As… on their page), not when picked up from the server.
      !j.dismissed && (j.action != .merge || !j.adopted) && (!j.voices.isDisjoint(with: mine) || j.request.person.map(mine.contains) == true)
    }
  }
  /// Voice-wide changes (Voices to Name).
  public var shownVoiceWide: [NamingJob] { jobs.filter { !$0.dismissed && $0.recording == nil && $0.action == .name } }

  // MARK: asking

  /// Starts a change: shown at once (the row says the new name), followed until Meeting Sync is done with it.
  @discardableResult
  public func start(_ request: NamingRequest, label: String, optimistic: String) -> String {
    for i in jobs.indices where !jobs[i].isRunning && jobs[i].request.sameRow(as: request) { jobs[i].dismissed = true }
    let job = NamingJob(request: request, label: label, optimistic: optimistic, started: now())
    jobs.append(job)
    Task { await run(job.id) }
    return job.id
  }

  /// A failed or lost change asked again.
  public func retry(_ id: String) {
    guard let j = job(id), j.canRetry else { return }
    dismiss(id)
    start(j.request, label: j.label, optimistic: j.optimistic)
  }

  /// Undo of a speaker naming: that speaker is not the person it became.
  public func undo(_ id: String) {
    guard let j = job(id), j.canUndo, case .nameSpeaker(let r, let s, _, _) = j.request, let p = j.isMe ? "me" : j.person else { return }
    dismiss(id)
    start(.notSpeaker(recording: r, speaker: s, person: p), label: j.who, optimistic: j.label)
  }

  public func dismiss(_ id: String) {
    guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
    jobs[i].dismissed = true
  }

  /// "Same Person" (joined into the voice named) or "Not Them" for a similar voice.
  public func answer(_ id: String, match: String, same: Bool) {
    guard let j = job(id), let person = j.person else { return }
    if case .sending? = j.answers[match] { return }
    set(id) { $0.answers[match] = .sending(same: same) }
    // As the phone asks it: the match joined into this voice, or this voice told it is not the match.
    let request: NamingRequest = same ? .merge(voice: match, into: person) : .notVoice(voice: person, person: match)
    Task {
      let ok = await quietly(request)
      set(id) { $0.answers[match] = ok ? (same ? .same : .not) : .failed(same: same) }
      if ok && same { revision += 1 }
    }
  }

  /// Picks up changes the server is still working on (another device's, or this Mac's before a restart), and those
  /// this Mac started but never saw end. At most every few seconds unless `force`.
  public func adopt(force: Bool = false) async {
    if !force, let l = lastAdopt, now().timeIntervalSince(l) < 5 { return }
    lastAdopt = now()
    guard let tasks = try? await backend.voiceTasks() else { return }
    let remembered = memory?.entries ?? [:]
    for t in tasks where !t.id.isEmpty && !jobs.contains(where: { $0.task?.id == t.id }) {
      let mine = remembered[t.id]
      let recent = (t.updated ?? .distantPast).timeIntervalSince(now()) > -NamingPolicy.giveUp
      guard t.status == .running || (mine != nil && recent) else { continue }
      let request = mine?.request ?? NamingRequest.adopted(t)
      var j = NamingJob(request: request, label: mine?.label ?? "", optimistic: mine?.optimistic ?? (t.asked?.name ?? t.name ?? ""), task: t,
                        phase: .running, started: mine?.at ?? t.asked?.at ?? t.started ?? now())
      j.adopted = true
      jobs.append(j)
      let id = j.id
      if t.status == .running { Task { await follow(id) } } else { settle(id, t) }
    }
    memory?.keep(Set(tasks.map(\.id)))
  }

  // MARK: following

  private func run(_ id: String) async {
    guard let request = job(id)?.request, request.post != nil else { return }
    do {
      let t = try await backend.startNaming(request)
      set(id) { $0.task = t; $0.phase = .running }
      // Picked up from the server's list while its 202 was on the way: it is this one.
      jobs.removeAll { $0.adopted && $0.id != id && !t.id.isEmpty && $0.task?.id == t.id }
      if t.status != .running || t.id.isEmpty { settle(id, t); return }
      if let j = job(id) { memory?.remember(t.id, NamingMemory.Entry(request: request, label: j.label, optimistic: j.optimistic, at: j.started)) }
      await follow(id)
    } catch {
      end(id, .failed(NamingActivity.message(error)))
    }
  }

  private func follow(_ id: String) async {
    guard following.insert(id).inserted else { return }
    defer { following.remove(id) }
    while let j = job(id), j.isRunning, let tid = j.task?.id, !tid.isEmpty {
      let elapsed = now().timeIntervalSince(j.started)
      if elapsed >= NamingPolicy.giveUp { end(id, .lost(.tooLong)); return }
      await sleep(NamingPolicy.delay(after: elapsed))
      do {
        let t = try await backend.voiceTask(tid)
        set(id) { $0.task = t }
        if t.status != .running { settle(id, t); return }
      } catch let e as GatewayError where e.status == 404 {
        end(id, .lost(.forgotten)); return
      } catch {
        // Offline for a moment, a slow server: asked again until the limit.
      }
    }
  }

  /// A change sent and followed without a row of its own (a similar voice's answer): true once done.
  private func quietly(_ request: NamingRequest) async -> Bool {
    do {
      var t = try await backend.startNaming(request)
      let begun = now()
      while t.status == .running, !t.id.isEmpty {
        let elapsed = now().timeIntervalSince(begun)
        if elapsed >= NamingPolicy.giveUp { return false }
        await sleep(NamingPolicy.delay(after: elapsed))
        t = try await backend.voiceTask(t.id)
      }
      return t.status == .done
    } catch { return false }
  }

  private func settle(_ id: String, _ t: VoiceTask) {
    set(id) { $0.task = t }
    // A sample moved: split off as a new voice (done), then joined into the voice picked, before it is over.
    if t.status == .done, case .split(_, _, let into?)? = job(id)?.request, let new = t.result?.person, new != into {
      Task {
        let joined = await quietly(.merge(voice: new, into: into))
        end(id, joined ? .done : .failed(String(localized: "The recording was split off, but it couldn't be joined to that voice.")))
      }
      return
    }
    end(id, t.status == .failed ? .failed(t.error ?? String(localized: "Meeting Sync could not do that")) : .done)
  }

  private func end(_ id: String, _ phase: NamingJob.Phase) {
    set(id) { $0.phase = phase; $0.finished = now() }
    if let tid = job(id)?.task?.id { memory?.forget(tid) }
    revision += 1
    guard let autoHide, let j = job(id), phase == .done || j.isLost else { return }
    Task {
      await sleep(autoHide)
      // A confirmation with similar voices still to review stays until it is closed.
      if let j = job(id), j.unanswered.isEmpty || j.isLost { dismiss(id) }
    }
  }

  private func set(_ id: String, _ change: (inout NamingJob) -> Void) {
    guard let i = jobs.firstIndex(where: { $0.id == id }) else { return }
    change(&jobs[i])
  }

  static func message(_ e: Error) -> String {
    if let g = e as? GatewayError {
      if g.status == 0 { return String(localized: "No connection to the server") }
      return g.message
    }
    return PlainReason.of(e)
  }
}

extension NamingRequest {
  /// About the same meeting speaker, or the same voice.
  func sameRow(as o: NamingRequest) -> Bool {
    if let r = recording, let s = speaker { return o.recording == r && o.speaker == s }
    return voice != nil && voice == o.voice && o.recording == nil
  }
}

/// The tasks started on this Mac, kept across a restart (the gateway also keeps `asked`; this covers a gateway that
/// restarted in between): task id → what was asked and how its row is called. Dropped once seen ending.
final class NamingMemory {
  struct Entry: Codable, Hashable {
    var request: NamingRequest
    var label: String
    var optimistic: String
    var at: Date
  }
  private let defaults: UserDefaults
  private let key = "naming.tasks"
  private let now: @Sendable () -> Date
  init(_ defaults: UserDefaults, now: @escaping @Sendable () -> Date) { self.defaults = defaults; self.now = now }

  var entries: [String: Entry] {
    guard let d = defaults.data(forKey: key) else { return [:] }
    return (try? JSONDecoder().decode([String: Entry].self, from: d)) ?? [:]
  }
  private func save(_ e: [String: Entry]) {
    let cut = now().addingTimeInterval(-2 * 3600)
    guard let d = try? JSONEncoder().encode(e.filter { $0.value.at > cut }) else { return }
    defaults.set(d, forKey: key)
  }
  func remember(_ id: String, _ e: Entry) { var all = entries; all[id] = e; save(all) }
  func forget(_ id: String) { var all = entries; all[id] = nil; save(all) }
  /// Only the tasks the server still knows.
  func keep(_ ids: Set<String>) { save(entries.filter { ids.contains($0.key) }) }
}

// MARK: - what the rows say

public extension MeetingDetail {
  /// The meeting as it will be once the changes are made: a speaker being named shows the new name at once (and in
  /// the transcript), one told "not" goes back to unnamed. A change that failed shows nothing (the old name is back);
  /// a finished one counts until the page has reloaded after it (`loadedAt`).
  func showing(_ jobs: [NamingJob], loadedAt: Date) -> MeetingDetail {
    var d = self
    for i in d.speakers.indices {
      let s = d.speakers[i]
      guard let j = jobs.last(where: { j in
        j.isFor(recording: id, speaker: s.speaker, voice: s.voice) && j.action != .merge && j.action != .other
          // A voice told it is not someone, or a sample of it, leaves who speaks here as it is.
          && (j.recording != nil || j.action == .name)
          && (j.isRunning || (j.isDone && (j.finished ?? .distantPast) > loadedAt))
      }) else { continue }
      if j.action == .not || j.isUnknown {
        d.speakers[i].named = false
        d.speakers[i].owner = false
        if !j.optimistic.isEmpty { d.speakers[i].label = j.optimistic }
      } else if j.isMe {
        d.speakers[i].owner = true
        d.speakers[i].named = true
      } else {
        d.speakers[i].label = j.who
        d.speakers[i].named = true
        d.speakers[i].owner = false
        d.speakers[i].person = j.task?.result?.person ?? j.request.person ?? s.person
      }
      d.speakers[i].guess = nil
    }
    return d
  }
}

/// The words for a change, as the rows, the banners and the sidebar say them (en/ru in Localizable.xcstrings).
public enum NamingText {
  /// The step at work: "Saving…", "Learning the voice…", "Comparing with other voices · 120 of 297",
  /// "Updating transcripts · 1 of 3 meetings".
  /// `compact`: "Comparing · 118/297", for a row beside its buttons, under the banner that says it in full (at 900 pt
  /// "Comparing voices · 118 of…" and then "· 118/2…" lost the count: Looks runs 44143201771, 44152698756).
  public static func step(_ j: NamingJob, compact: Bool = false) -> String {
    guard j.phase != .starting, let t = j.task else { return String(localized: "Saving…") }
    guard let s = t.current else { return String(localized: "Finishing…") }
    switch s.key {
    case "saving": return String(localized: "Saving…")
    case "learning": return String(localized: "Learning the voice…")
    // Short enough for a row at 900 pt in Russian with its numbers (the longer "Сравниваю с другими голосами · 118 из
    // 297" lost them: Looks run 44140611713, 50-naming-progress); the banner says the same.
    case "searching":
      guard s.total > 0 else { return String(localized: "Comparing voices…") }
      return compact ? String(localized: "Comparing · \(s.done)/\(s.total)") : String(localized: "Comparing voices · \(s.done) of \(s.total)")
    default:
      guard s.total > 0 else { return String(localized: "Updating meetings…") }
      return compact ? String(localized: "Updating · \(s.done)/\(s.total)") : String(localized: "Updating meetings · \(s.done) of \(s.total)")
    }
  }

  /// The banner's first line.
  public static func title(_ j: NamingJob) -> String {
    let who = j.who
    switch j.phase {
    case .starting, .running:
      if let words = sampleTitle(j, done: false) { return words }
      switch j.action {
      case .name where j.isUnknown: return String(localized: "Marking \(j.label) as someone else")
      case .name: return j.isMe ? String(localized: "Marking your voice") : String(localized: "Naming \(who)")
      case .not: return j.request.person == "me" ? String(localized: "Marking this voice as not yours") : String(localized: "Removing \(j.label) from this voice")
      case .merge: return String(localized: "Joining voices")
      case .other: return String(localized: "Updating voices")
      }
    case .done:
      if let words = sampleTitle(j, done: true) { return words }
      switch j.action {
      case .name where j.isUnknown: return String(localized: "Marked \(j.label) as someone else")
      case .name: return j.isMe ? String(localized: "Marked as you") : String(localized: "Named \(who)")
      case .not: return j.request.person == "me" ? String(localized: "Marked as not you") : String(localized: "Removed \(j.label) from this voice")
      case .merge: return String(localized: "Voices joined")
      case .other: return String(localized: "Voices updated")
      }
    case .failed:
      return j.action == .name && !j.isMe ? String(localized: "Couldn't name \(who)") : String(localized: "Couldn't finish this change")
    case .lost:
      return String(localized: "Lost track of this change")
    }
  }

  /// A person page's changes in their own words: a sample split off or moved, two voices told apart.
  /// Backs the screen feature people.voices.sample_split, people.voices.sample_move, people.voices.not_same.
  static func sampleTitle(_ j: NamingJob, done: Bool) -> String? {
    switch j.request {
    case .split(_, _, nil):
      return done ? String(localized: "Split off “\(j.label)” as a new voice") : String(localized: "Splitting off “\(j.label)”")
    case .split(_, _, _?):
      return done ? String(localized: "Moved “\(j.label)” to \(j.optimistic)") : String(localized: "Moving “\(j.label)” to \(j.optimistic)")
    case .notVoice where !j.label.isEmpty && !j.adopted:
      return done ? String(localized: "\(j.optimistic) and \(j.label) are told apart") : String(localized: "Telling \(j.optimistic) and \(j.label) apart")
    default:
      return nil
    }
  }

  /// The banner's second line: the step while it works; once done, the meetings updated ("Updated in 3 meetings");
  /// why it failed; what happens when lost.
  public static func detail(_ j: NamingJob) -> String {
    switch j.phase {
    case .starting, .running: return step(j)
    case .failed(let why): return why
    case .lost(.forgotten): return String(localized: "Meeting Sync restarted or forgot it. Showing what it has now.")
    case .lost(.tooLong): return String(localized: "Still not finished after 10 minutes. Showing what Meeting Sync has now.")
    case .done:
      guard let n = j.task?.meetingsUpdated else { return "" }
      return n == 0 ? String(localized: "Transcripts were already up to date") : updated(n)
    }
  }

  /// "Updated in 3 meetings" ("Обновлено в 3 встречах").
  public static func updated(_ n: Int) -> String { String(localized: "Updated in \(n) meetings") }

  /// Once done, whether it changed other voices (the owner asked: "is it reprocessing other voices?"): the ones
  /// Meeting Sync joined on its own, or that it compared them and changed none.
  public static func others(_ j: NamingJob) -> String? {
    guard j.isDone, let t = j.task else { return nil }
    let n = t.merged.count
    if n > 0 { return String(localized: "Also recognised \(n) voices that were the same person") }
    guard let c = t.compared else { return nil }
    return String(localized: "Compared with \(c) other voices") + " — " + String(localized: "none changed")
  }

  /// "3 similar voices" (left as they were, to review).
  public static func similar(_ n: Int) -> String { String(localized: "\(n) similar voices") }

  /// The sidebar's activity while changes run.
  public static func activity(_ running: [NamingJob]) -> String {
    running.count == 1 ? title(running[0]) : String(localized: "Naming \(running.count) voices")
  }

  /// A similar voice's line: "62% similar · 2 meetings" (its meeting on a line of its own), or what was answered.
  public static func match(_ m: VoiceTask.Match, answer: NamingJob.Answer?) -> String {
    switch answer {
    case .sending?: return String(localized: "Saving…")
    case .same?: return String(localized: "Same person — joined")
    case .not?: return String(localized: "Not them — won't be suggested again")
    case .failed?: return String(localized: "Couldn't save. Try again.")
    case nil: break
    }
    if m.merged { return String(localized: "Same voice — joined automatically") }
    var parts: [String] = []
    if let s = m.score { parts.append(String(localized: "\(Int((s * 100).rounded()))% similar")) }
    if let n = m.meetings, n > 0 { parts.append(String(localized: "\(n) meetings")) }
    return parts.joined(separator: " · ")
  }
}

// MARK: - the progress sheet (as Android's SusVoiceProgress)

/// One row of the progress sheet: a step, its state (spinner, check, failed, waiting) and its counts.
public struct NamingLine: Hashable, Sendable {
  public var key: String
  public var state: VoiceTask.StepState
  public var text: String
  public var detail: String?
  /// How far the running step is, 0…1, when it counts.
  public var fraction: Double?
}

public extension NamingText {
  /// The steps as the sheet lists them (skipped ones left out), in Android's words: "Name saved: Jan Novak",
  /// "Learning the voice from 6 samples", "Searching other recordings" with "For similar voices · 120 of 297 compared",
  /// "Updating transcripts" with "1 of 3".
  static func lines(_ j: NamingJob) -> [NamingLine] {
    let steps: [VoiceTask.Step]
    if let t = j.task, !t.id.isEmpty || t.status != .done {
      steps = t.steps
    } else if j.task != nil {
      // A server that answered at once: saved and relabelled.
      steps = [.init(key: "saving", state: .done), .init(key: "relabelling", state: .done, done: j.task?.result?.relabelled ?? 0,
                                                          total: j.task?.result?.relabelled ?? 0)]
    } else {
      // Before the 202 (or refused): the first step.
      steps = VoiceTask.stepKeys.enumerated().map { i, k in
        .init(key: k, state: i > 0 ? .pending : j.isFailed ? .failed : .running)
      }
    }
    let kind = j.task?.kind ?? j.action.rawValue
    let suggested = j.task?.suggested.count ?? 0, merged = j.task?.merged.count ?? 0
    return steps.compactMap { s in
      guard s.state != .skipped else { return nil }
      let done = s.state == .done, running = s.state == .running
      let fraction = running && s.total > 0 ? Double(s.done) / Double(s.total) : nil
      switch s.key {
      case "saving":
        let text: String
        switch kind {
        case "merge": text = done ? String(localized: "Voices joined") : String(localized: "Joining the voices")
        case "split": text = done ? String(localized: "Sample split off") : String(localized: "Splitting off the sample")
        case "not": text = done ? String(localized: "Answer saved") : String(localized: "Saving your answer")
        default: text = done ? String(localized: "Name saved: \(j.who)") : String(localized: "Saving name")
        }
        return NamingLine(key: s.key, state: s.state, text: text, detail: nil, fraction: nil)
      case "learning":
        let text = s.total > 0
          ? (done ? String(localized: "Learned the voice from \(s.total) samples") : String(localized: "Learning the voice from \(s.total) samples"))
          : (done ? String(localized: "Voice learned") : String(localized: "Learning the voice"))
        return NamingLine(key: s.key, state: s.state, text: text, detail: nil, fraction: fraction)
      case "searching":
        let text = done
          ? (suggested + merged == 0 ? String(localized: "No similar voices in other recordings") : String(localized: "Found \(suggested + merged) matches"))
          : String(localized: "Searching other recordings")
        let detail: String? = done ? (s.total > 0 ? String(localized: "\(s.total) voices compared") : nil)
          : running && s.total > 0 ? String(localized: "For similar voices · \(s.done) of \(s.total) compared")
          : String(localized: "For similar voices")
        return NamingLine(key: s.key, state: s.state, text: text, detail: detail, fraction: fraction)
      default:
        let text = done ? (s.total == 0 ? String(localized: "Transcripts already up to date") : String(localized: "Updated \(s.total) transcripts"))
          : String(localized: "Updating transcripts")
        let detail: String? = running && s.total > 0 ? String(localized: "\(s.done) of \(s.total)") : nil
        return NamingLine(key: s.key, state: s.state, text: text, detail: detail, fraction: fraction)
      }
    }
  }

  /// Once done, the one row that sums it up: "Relabelled 2 recordings".
  static func summaryRow(_ j: NamingJob) -> String {
    let r = j.task?.meetingsUpdated ?? 0
    return r > 0 ? String(localized: "Relabelled \(r) recordings") : String(localized: "No transcripts needed changes")
  }

  /// Its second line: "Learned from 6 samples · 297 voices compared".
  static func summaryDetail(_ j: NamingJob) -> String? {
    var parts: [String] = []
    if let l = j.task?.step("learning"), l.state == .done, l.total > 0 { parts.append(String(localized: "Learned from \(l.total) samples")) }
    if let c = j.task?.compared { parts.append(String(localized: "\(c) voices compared")) }
    return parts.isEmpty ? nil : parts.joined(separator: " · ")
  }

  /// Under the sheet's title: that closing it does not stop anything; once done, where it shows; why it failed.
  static func note(_ j: NamingJob) -> String {
    switch j.phase {
    case .starting, .running: return String(localized: "You can close this: it keeps going, and the meeting shows when it's done.")
    case .done: return String(localized: "Transcripts, People and this person's page now show it.")
    case .failed(let why): return why
    case .lost: return detail(j)
    }
  }
}
