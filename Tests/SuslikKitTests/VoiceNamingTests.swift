import Foundation
import Testing
@testable import SuslikKit

/// Naming a voice with its progress (feature: meetings.voice_naming_progress): Meeting Sync's task as the gateway passes
/// it on, the requests, what the rows say, and the app-wide activity that follows the tasks.
@Suite struct VoiceTaskTests {
  static let running = #"""
  {"id":"vt-3f2a9c","kind":"name","voice":"v_12","name":"Jan Novak","status":"running","error":null,
   "steps":[{"key":"saving","state":"done","done":0,"total":0},{"key":"learning","state":"done","done":6,"total":6},
            {"key":"searching","state":"running","done":120,"total":297},{"key":"relabelling","state":"pending","done":0,"total":0}],
   "matches":[{"id":"v_31","label":"Voice 31","named":false,"owner":false,"score":null,"state":"merged","meetings":null,"recordings":[]},
              {"id":"v_40","label":"Voice 40","named":false,"owner":false,"score":0.62,"state":"suggested","meetings":2,
               "recordings":[{"id":"rec_a","title":"Board prep","date":"2026-10-27T10:00:00"}]}],
   "result":null,"started_at":1794900000.5,"updated_at":1794900004.25,"version":12,
   "asked":{"action":"name","recording":"rec_coffee","speaker":1,"voice":null,"person":"p_jan","name":"Jan Novak","at":1794900000}}
  """#

  @Test func readsTheTask() throws {
    let t = try VoiceTask.parse(Data(Self.running.utf8))
    #expect(t.id == "vt-3f2a9c" && t.kind == "name" && t.voice == "v_12" && t.status == .running && !t.finished)
    #expect(t.steps.map(\.key) == VoiceTask.stepKeys)
    #expect(t.current == VoiceTask.Step(key: "searching", state: .running, done: 120, total: 297))
    #expect(t.merged.map(\.id) == ["v_31"] && t.suggested.map(\.id) == ["v_40"])
    #expect(t.suggested[0].score == 0.62 && t.suggested[0].meetings == 2 && t.suggested[0].recordings.first?.title == "Board prep")
    #expect(t.merged[0].score == nil && t.merged[0].meetings == nil)
    #expect(t.result == nil)
    #expect(t.asked == VoiceTask.Asked(action: "name", recording: "rec_coffee", speaker: 1, voice: nil, person: "p_jan", name: "Jan Novak",
                                       at: Date(timeIntervalSince1970: 1_794_900_000)))
    #expect(t.started == Date(timeIntervalSince1970: 1_794_900_000.5) && t.updated == Date(timeIntervalSince1970: 1_794_900_004.25))
  }

  @Test func missingAndUnknownPartsAreHarmless() throws {
    // An older Meeting Sync: no steps, an unknown state, no asked; a newer one: a step this app does not know.
    let t = try VoiceTask.parse(Data(#"{"id":"vt-1","status":"weird","steps":[{"key":"saving","state":"thinking"},{"key":"new","state":"running"}]}"#.utf8))
    #expect(t.status == .running && t.steps.allSatisfy { $0.state == .pending } && t.matches.isEmpty && t.asked == nil)
    #expect(t.current?.key == "saving")
  }

  @Test func doneAndCounts() throws {
    let json = #"""
    {"id":"vt-2","kind":"name","status":"done","steps":[{"key":"saving","state":"done"},{"key":"learning","state":"done","done":6,"total":6},
     {"key":"searching","state":"done","done":297,"total":297},{"key":"relabelling","state":"done","done":3,"total":3}],
     "result":{"speaker":1,"person":"v_12","name":"Jan Novak","relabelled":3}}
    """#
    let t = try VoiceTask.parse(Data(json.utf8))
    #expect(t.finished && t.current == nil && t.compared == 297 && t.meetingsUpdated == 3)
    #expect(t.result == VoiceTask.Outcome(speaker: 1, person: "v_12", name: "Jan Novak", relabelled: 3, meetings: nil, mergedInto: nil))
    // A voice naming's answer.
    let v = try VoiceTask.parse(Data(#"{"id":"vt-3","status":"done","result":{"person":"p_1","name":"Ann","meetings":5,"merged_into":"p_1","relabelled":4}}"#.utf8))
    #expect(v.result?.meetings == 5 && v.result?.mergedInto == "p_1" && v.meetingsUpdated == 4 && v.compared == nil)
  }

  @Test func aServerWithoutTasksAnswersDone() {
    // The ids are "vt-…": the old check (ids starting with "t") took every task for a synchronous answer.
    #expect(VoiceTask.answer(J(["id": "vt-9", "status": "running"])).status == .running)
    let sync = VoiceTask.answer(J(["speaker": 1, "person": "v_12", "name": "Jan", "relabelled": 1]))
    #expect(sync.id.isEmpty && sync.status == .done && sync.result?.person == "v_12" && sync.result?.relabelled == 1)
  }

  @Test func listNewestFirst() throws {
    let list = try VoiceTask.parseList(Data(#"{"tasks":[{"id":"vt-b","status":"running"},{"id":"vt-a","status":"done"}]}"#.utf8))
    #expect(list.map(\.id) == ["vt-b", "vt-a"])
  }
}

@Suite struct NamingRequestTests {
  @Test func routesAndBodies() {
    let r = NamingRequest.nameSpeaker(recording: "rec 1/x", speaker: 2, name: "Jan", personId: "p_jan").post
    #expect(r?.path == "api/v1/meetings/v1/recordings/rec%201%2Fx/speakers/2/name" && r?.body == ["name": "Jan", "person_id": "p_jan"])
    #expect(NamingRequest.nameSpeaker(recording: "r", speaker: 0, name: "New", personId: nil).post?.body == ["name": "New"])
    #expect(NamingRequest.notSpeaker(recording: "r", speaker: 1, person: "me").post?.path == "api/v1/meetings/v1/recordings/r/speakers/1/not")
    #expect(NamingRequest.nameVoice(voice: "v_7", name: "Ann", personId: nil).post?.path == "api/v1/meetings/v1/voices/v_7/name")
    #expect(NamingRequest.notVoice(voice: "v_7", person: "v_1").post?.body == ["person": "v_1"])
    #expect(NamingRequest.merge(voice: "v_7", into: "v_1").post?.path == "api/v1/meetings/v1/voices/v_7/merge")
    #expect(NamingRequest.merge(voice: "v_7", into: "v_1").post?.body == ["into": "v_1"])
    #expect(NamingRequest.other(kind: "split", voice: "v_7").post == nil)
  }

  @Test func adoptedFromWhatWasAsked() throws {
    let t = try VoiceTask.parse(Data(VoiceTaskTests.running.utf8))
    #expect(NamingRequest.adopted(t) == .nameSpeaker(recording: "rec_coffee", speaker: 1, name: "Jan Novak", personId: "p_jan"))
    // No `asked` (a gateway that restarted): the task's own voice.
    var bare = t
    bare.asked = nil
    #expect(NamingRequest.adopted(bare) == .nameVoice(voice: "v_12", name: "Jan Novak", personId: nil))
    bare.kind = "merge"
    #expect(NamingRequest.adopted(bare) == .merge(voice: "v_12", into: ""))
    bare.kind = "split"
    #expect(NamingRequest.adopted(bare) == .other(kind: "split", voice: "v_12"))
  }

  @Test func pollsOftenThenLess() {
    #expect(NamingPolicy.delay(after: 0) == 1 && NamingPolicy.delay(after: 29) == 1)
    #expect(NamingPolicy.delay(after: 31) == 3 && NamingPolicy.delay(after: 200) == 5)
    #expect(NamingPolicy.giveUp == 600)
  }
}

@Suite struct NamingTextTests {
  func job(_ steps: [VoiceTask.Step], status: VoiceTask.Status = .running, matches: [VoiceTask.Match] = [], result: VoiceTask.Outcome? = nil,
           phase: NamingJob.Phase = .running) -> NamingJob {
    NamingJob(request: .nameSpeaker(recording: "r", speaker: 1, name: "Jan Novak", personId: nil), label: "Speaker 2", optimistic: "Jan Novak",
              task: VoiceTask(id: "vt-1", status: status, steps: steps, matches: matches, result: result), phase: phase)
  }

  @Test func eachStep() {
    #expect(NamingText.step(job([.init(key: "saving", state: .running)])) == "Saving…")
    #expect(NamingText.step(job([.init(key: "saving", state: .done), .init(key: "learning", state: .running, done: 2, total: 6)])) == "Learning the voice…")
    #expect(NamingText.step(job([.init(key: "searching", state: .running, done: 120, total: 297)])) == "Comparing voices · 120 of 297")
    #expect(NamingText.step(job([.init(key: "relabelling", state: .running, done: 1, total: 3)])) == "Updating meetings · 1 of 3")
    #expect(NamingText.step(job([.init(key: "searching", state: .running, done: 118, total: 297)]), compact: true) == "Comparing · 118/297")
    #expect(NamingText.step(job([.init(key: "relabelling", state: .running, done: 1, total: 3)]), compact: true) == "Updating · 1/3")
    #expect(NamingText.step(job([.init(key: "relabelling", state: .running)])) == "Updating meetings…")
    // Between the 202 and the first poll.
    var starting = job([])
    starting.phase = .starting
    #expect(NamingText.step(starting) == "Saving…")
    #expect(NamingText.title(starting) == "Naming Jan Novak")
  }

  @Test func finishedSaysWhatElseChanged() {
    let done: [VoiceTask.Step] = [.init(key: "searching", state: .done, done: 297, total: 297), .init(key: "relabelling", state: .done, done: 3, total: 3)]
    let merged = VoiceTask.Match(id: "v_31", label: "Voice 31", named: false, owner: false, score: nil, merged: true, meetings: nil, recordings: [])
    let similar = VoiceTask.Match(id: "v_40", label: "Voice 40", named: false, owner: false, score: 0.62, merged: false, meetings: 2,
                                  recordings: [.init(id: "rec_a", title: "Board prep", date: nil)])
    let j = job(done, status: .done, matches: [merged, similar], result: .init(speaker: 1, person: "v_12", name: "Jan Novak", relabelled: 3), phase: .done)
    #expect(NamingText.title(j) == "Named Jan Novak")
    #expect(NamingText.detail(j) == "Updated in 3 meetings")
    #expect(NamingText.others(j) == "Also recognised 1 voices that were the same person")
    #expect(j.unanswered.map(\.id) == ["v_40"] && j.canUndo)
    #expect(NamingText.match(similar, answer: nil) == "62% similar · 2 meetings")
    #expect(NamingText.match(merged, answer: nil) == "Same voice — joined automatically")
    #expect(NamingText.match(similar, answer: .not) == "Not them — won't be suggested again")
    let quiet = job(done, status: .done, result: .init(speaker: 1, person: "v_12", name: "Jan Novak", relabelled: 3), phase: .done)
    // Not merged, only compared: it says so (the owner asked whether other voices are reprocessed).
    #expect(NamingText.others(quiet) == "Compared with 297 other voices — none changed")
  }

  @Test func theSheetsSteps() {
    let running = job([.init(key: "saving", state: .done), .init(key: "learning", state: .done, done: 6, total: 6),
                       .init(key: "searching", state: .running, done: 120, total: 297), .init(key: "relabelling", state: .pending)])
    let lines = NamingText.lines(running)
    #expect(lines.map(\.text) == ["Name saved: Jan Novak", "Learned the voice from 6 samples", "Searching other recordings", "Updating transcripts"])
    #expect(lines.map(\.state) == [.done, .done, .running, .pending])
    #expect(lines[2].detail == "For similar voices · 120 of 297 compared" && lines[2].fraction.map { abs($0 - 120.0 / 297) < 0.001 } == true)
    let done = job([.init(key: "saving", state: .done), .init(key: "learning", state: .done, done: 6, total: 6),
                    .init(key: "searching", state: .done, done: 297, total: 297), .init(key: "relabelling", state: .done, done: 2, total: 2)],
                   status: .done, result: .init(speaker: 1, person: "v_12", name: "Jan Novak", relabelled: 2), phase: .done)
    #expect(NamingText.lines(done).map(\.text) == ["Name saved: Jan Novak", "Learned the voice from 6 samples", "No similar voices in other recordings",
                                                    "Updated 2 transcripts"])
    #expect(NamingText.lines(done)[2].detail == "297 voices compared")
    #expect(NamingText.summaryRow(done) == "Relabelled 2 recordings" && NamingText.summaryDetail(done) == "Learned from 6 samples · 297 voices compared")
    // A step that was not needed is not listed; before the 202, the first step runs.
    let skipped = job([.init(key: "saving", state: .done), .init(key: "learning", state: .skipped), .init(key: "searching", state: .skipped),
                       .init(key: "relabelling", state: .running, done: 1, total: 3)])
    #expect(NamingText.lines(skipped).map(\.key) == ["saving", "relabelling"] && NamingText.lines(skipped)[1].detail == "1 of 3")
    var starting = job([])
    starting.task = nil
    starting.phase = .starting
    #expect(NamingText.lines(starting).map(\.state) == [.running, .pending, .pending, .pending])
  }

  @Test func failedAndLost() {
    #expect(NamingText.title(job([], phase: .failed("busy"))) == "Couldn't name Jan Novak")
    #expect(NamingText.detail(job([], phase: .failed("busy"))) == "busy")
    #expect(NamingText.title(job([], phase: .lost(.forgotten))) == "Lost track of this change")
    #expect(job([], phase: .lost(.forgotten)).canRetry && !job([], phase: .running).canRetry)
  }
}

/// A Meeting Sync that answers from a script: each task id's polls in order (the last one repeats), or 404.
actor FakeNaming: NamingBackend {
  var asked: [NamingRequest] = []
  var polls: [String: [VoiceTask]] = [:]
  var gone: Set<String> = []
  var list: [VoiceTask] = []
  var next: [VoiceTask] = []
  var refuse: GatewayError?

  func script(start: [VoiceTask], polls: [String: [VoiceTask]] = [:], list: [VoiceTask] = [], gone: Set<String> = [], refuse: GatewayError? = nil) {
    next = start; self.polls = polls; self.list = list; self.gone = gone; self.refuse = refuse
  }

  func startNaming(_ request: NamingRequest) async throws -> VoiceTask {
    asked.append(request)
    if let refuse { throw refuse }
    return next.isEmpty ? VoiceTask(id: "", status: .done) : next.removeFirst()
  }
  func voiceTask(_ id: String) async throws -> VoiceTask {
    if gone.contains(id) { throw GatewayError(status: 404, message: "no such task") }
    guard var q = polls[id], !q.isEmpty else { throw GatewayError(status: 404, message: "no such task") }
    let t = q.removeFirst()
    polls[id] = q.isEmpty ? [t] : q
    return t
  }
  func voiceTasks() async throws -> [VoiceTask] { list }
}

/// A clock that moves only when the activity waits.
final class FakeClock: @unchecked Sendable {
  private let lock = NSLock()
  private var t = Date(timeIntervalSince1970: 1_794_900_000)
  var now: Date { lock.withLock { t } }
  func advance(_ s: Double) { lock.withLock { t = t.addingTimeInterval(s) } }
}

@MainActor @Suite struct NamingActivityTests {
  let clock = FakeClock()
  let server = FakeNaming()

  func activity() -> NamingActivity {
    let clock = clock
    return NamingActivity(backend: server, autoHide: nil, now: { clock.now }, sleep: { s in clock.advance(s); await Task.yield() })
  }

  func until(_ ok: @MainActor () -> Bool) async {
    for _ in 0..<2000 where !ok() { try? await Task.sleep(nanoseconds: 1_000_000) }
  }

  static func task(_ id: String, _ status: VoiceTask.Status, searching: Int = 0, result: VoiceTask.Outcome? = nil, error: String? = nil,
                   matches: [VoiceTask.Match] = []) -> VoiceTask {
    VoiceTask(id: id, status: status, error: error,
              steps: [.init(key: "saving", state: .done), .init(key: "searching", state: status == .running ? .running : .done, done: searching, total: 297)],
              matches: matches, result: result)
  }

  static let detail = MeetingDetail(id: "rec_coffee", title: "Coffee", start: nil, duration: nil, description: "", keyPoints: [], decisions: [], actions: [],
                                    speakers: [.init(speaker: 0, label: "Alex", person: "owner", named: true, owner: true),
                                               .init(speaker: 1, label: "Speaker 2", person: "v_12", named: false, owner: false, voice: "v_12",
                                                     guess: .init(name: "Jan", confidence: 0.8, evidence: nil, personId: nil))],
                                    place: nil, talk: [:])

  @Test func followsANamingToTheEnd() async throws {
    let a = activity()
    await server.script(start: [Self.task("vt-1", .running)],
                        polls: ["vt-1": [Self.task("vt-1", .running, searching: 120), Self.task("vt-1", .done, searching: 297,
                                                                                            result: .init(speaker: 1, person: "v_12", name: "Jan Novak", relabelled: 2))]])
    let loaded = clock.now
    let id = a.start(.nameSpeaker(recording: "rec_coffee", speaker: 1, name: "Jan Novak", personId: "p_jan"), label: "Speaker 2", optimistic: "Jan Novak")
    // At once: the row says the new name (and the transcript with it), before the server has answered.
    let shown = Self.detail.showing(a.jobs, loadedAt: loaded)
    #expect(shown.speakers[1].label == "Jan Novak" && shown.speakers[1].named && shown.speakers[1].guess == nil)
    #expect(shown.name(of: 1) == "Jan Novak")
    #expect(a.job(recording: "rec_coffee", speaker: 1, voice: "v_12")?.id == id && a.running.count == 1)
    await until { a.job(id)?.isDone == true }
    let j = try #require(a.job(id))
    #expect(j.isDone && a.revision == 1 && j.task?.result?.relabelled == 2 && NamingText.title(j) == "Named Jan Novak")
    // Until the page reloads, the finished name still shows; after, the server's answer does.
    #expect(Self.detail.showing(a.jobs, loadedAt: loaded).speakers[1].label == "Jan Novak")
    clock.advance(1)
    #expect(Self.detail.showing(a.jobs, loadedAt: clock.now).speakers[1].label == "Speaker 2")
    #expect(await server.asked == [.nameSpeaker(recording: "rec_coffee", speaker: 1, name: "Jan Novak", personId: "p_jan")])
  }

  @Test func aFailureRollsTheNameBack() async throws {
    let a = activity()
    await server.script(start: [Self.task("vt-2", .running)], polls: ["vt-2": [Self.task("vt-2", .failed, error: "The voice bank is busy")]])
    let loaded = clock.now
    let id = a.start(.nameSpeaker(recording: "rec_coffee", speaker: 1, name: "Jan Novak", personId: nil), label: "Speaker 2", optimistic: "Jan Novak")
    await until { a.job(id)?.isRunning == false }
    #expect(a.job(id)?.phase == .failed("The voice bank is busy"))
    #expect(Self.detail.showing(a.jobs, loadedAt: loaded).speakers[1].label == "Speaker 2")
    // Retry asks again, as a new change for the same row.
    await server.script(start: [Self.task("vt-3", .done, result: .init(speaker: 1, person: "v_12", name: "Jan Novak", relabelled: 1))])
    a.retry(id)
    await until { a.jobs.last?.isDone == true }
    #expect(a.job(id)?.dismissed == true && a.jobs.count == 2 && a.job(recording: "rec_coffee", speaker: 1, voice: nil)?.isDone == true)
  }

  @Test func aRefusedRequestFailsAtOnce() async {
    let a = activity()
    await server.script(start: [], refuse: GatewayError(status: 400, message: "name required"))
    let id = a.start(.nameVoice(voice: "v_7", name: "x", personId: nil), label: "Voice 7", optimistic: "x")
    await until { a.job(id)?.isRunning == false }
    #expect(a.job(id)?.phase == .failed("name required"))
  }

  @Test func forgottenOrTooLongIsLost() async {
    let a = activity()
    await server.script(start: [Self.task("vt-4", .running), Self.task("vt-5", .running)], polls: ["vt-5": [Self.task("vt-5", .running)]], gone: ["vt-4"])
    let forgotten = a.start(.nameVoice(voice: "v_7", name: "Ann", personId: nil), label: "Voice 7", optimistic: "Ann")
    await until { a.job(forgotten)?.isRunning == false }
    #expect(a.job(forgotten)?.phase == .lost(.forgotten) && a.revision == 1)
    let slow = a.start(.nameVoice(voice: "v_8", name: "Bo", personId: nil), label: "Voice 8", optimistic: "Bo")
    await until { a.job(slow)?.isRunning == false }
    #expect(a.job(slow)?.phase == .lost(.tooLong))
    #expect(clock.now.timeIntervalSince(a.job(slow)!.started) >= NamingPolicy.giveUp)
  }

  @Test func undoAndSimilarVoices() async throws {
    let a = activity()
    let similar = VoiceTask.Match(id: "v_40", label: "Voice 40", named: false, owner: false, score: 0.6, merged: false, meetings: 1, recordings: [])
    await server.script(start: [Self.task("vt-6", .done, result: .init(speaker: 1, person: "v_12", name: "Jan Novak", relabelled: 1), matches: [similar])])
    let id = a.start(.nameSpeaker(recording: "rec_coffee", speaker: 1, name: "Jan Novak", personId: nil), label: "Speaker 2", optimistic: "Jan Novak")
    await until { a.job(id)?.isDone == true }
    await server.script(start: [Self.task("vt-7", .done)])
    a.answer(id, match: "v_40", same: true)
    await until { a.job(id)?.answers["v_40"] == .same }
    #expect(a.job(id)?.unanswered.isEmpty == true)
    await server.script(start: [Self.task("vt-8", .running)], polls: ["vt-8": [Self.task("vt-8", .done)]])
    a.undo(id)
    #expect(a.job(id)?.dismissed == true)
    // While the undo runs, the row is unnamed again under its old label.
    let undoing = try #require(a.job(recording: "rec_coffee", speaker: 1, voice: nil))
    #expect(undoing.action == .not && Self.detail.showing(a.jobs, loadedAt: clock.now).speakers[1].named == false)
    #expect(NamingText.title(undoing) == "Removing Jan Novak from this voice")
    await until { undoing.id != id && a.job(undoing.id)?.isDone == true }
    #expect(await server.asked.suffix(2) == [.merge(voice: "v_40", into: "v_12"), .notSpeaker(recording: "rec_coffee", speaker: 1, person: "v_12")])
    // Not Them, as the phone asks it: this voice is not that one.
    await server.script(start: [Self.task("vt-9", .done)])
    a.answer(id, match: "v_41", same: false)
    await until { a.job(id)?.answers["v_41"] == .not }
    #expect(await server.asked.last == .notVoice(voice: "v_12", person: "v_41"))
  }

  @Test func adoptsWhatTheServerIsStillDoing() async throws {
    let a = activity()
    let running = try VoiceTask.parse(Data(VoiceTaskTests.running.utf8))
    let old = VoiceTask(id: "vt-old", status: .done, updated: clock.now)
    await server.script(start: [], polls: ["vt-3f2a9c": [VoiceTask(id: "vt-3f2a9c", status: .done, result: .init(person: "v_12", name: "Jan Novak"))]],
                        list: [running, old])
    await a.adopt(force: true)
    // The running one, mapped to its meeting's speaker by what was asked; a finished one this Mac never followed is not news.
    #expect(a.jobs.count == 1 && a.jobs[0].adopted && a.jobs[0].recording == "rec_coffee" && a.jobs[0].speaker == 1)
    #expect(a.job(recording: "rec_coffee", speaker: 1, voice: nil)?.request == .nameSpeaker(recording: "rec_coffee", speaker: 1, name: "Jan Novak", personId: "p_jan"))
    await a.adopt(force: true)
    #expect(a.jobs.count == 1)
    await until { a.jobs[0].isDone }
    #expect(a.jobs[0].isDone)
  }

  @Test func remembersItsTasksAcrossARestart() async throws {
    let defaults = try #require(UserDefaults(suiteName: "naming-test-\(UUID().uuidString)"))
    let clock = clock
    await server.script(start: [Self.task("vt-9", .running)], polls: ["vt-9": [Self.task("vt-9", .running)]])
    // (Its next poll is an hour away: the app quits before it.)
    let first = NamingActivity(backend: server, defaults: defaults, autoHide: nil, now: { clock.now },
                               sleep: { _ in try? await Task.sleep(nanoseconds: 3_600_000_000_000) })
    first.start(.nameVoice(voice: "v_7", name: "Ann", personId: nil), label: "Voice 7", optimistic: "Ann")
    await until { first.jobs.first?.task?.id == "vt-9" }
    try await Task.sleep(nanoseconds: 20_000_000)
    // Quit before the end; on the next launch the server says it finished (no `asked`: an older gateway).
    let done = VoiceTask(id: "vt-9", kind: "name", voice: "v_7", status: .done, result: .init(person: "v_7", name: "Ann", relabelled: 2, meetings: 2),
                         updated: clock.now)
    await server.script(start: [], list: [done])
    let second = NamingActivity(backend: server, defaults: defaults, autoHide: nil, now: { clock.now }, sleep: { _ in await Task.yield() })
    await second.adopt(force: true)
    let j = try #require(second.jobs.first)
    #expect(j.isDone && j.label == "Voice 7" && j.request == .nameVoice(voice: "v_7", name: "Ann", personId: nil) && second.job(voice: "v_7") != nil)
    #expect(NamingText.detail(j) == "Updated in 2 meetings")
  }
}
