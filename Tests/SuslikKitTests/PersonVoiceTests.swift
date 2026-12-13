import Foundation
import Testing
@testable import SuslikKit

/// A person's voice on their page, on the Mac and the iPhone (SuslikUI PersonVoiceSection): what it is built from,
/// what each sample offers, the voices to pick, the requests every fix sends, and the demo server answering them.
@Suite struct PersonVoiceTests {
  static let detailJSON = #"""
  {"id":"v_12","name":"Jan Novak","owner":false,"label":"Jan Novak","meetings":2,"seconds":610.5,"last_seen":"2026-10-10T15:30:00-04:00",
   "samples":[
     {"source":"telegram:own1.ogg","in_voiceprint":true,"confirmed":false,"seconds":9.0,"kind":"voice note","title":"own1.ogg"},
     {"source":"meeting:job_a:1","in_voiceprint":true,"confirmed":true,"seconds":266.2,"kind":"meeting","job":"job_a","speaker":1,
      "title":"Weekly sync","date":"2026-10-03T10:00:00","score":null},
     {"source":"meeting:job_b:2","in_voiceprint":true,"confirmed":false,"seconds":120.0,"kind":"meeting","job":"job_b","speaker":2,
      "title":"","date":"2026-10-09T10:00:00","score":0.82},
     {"source":"meeting:job_c:0","in_voiceprint":false,"confirmed":false,"seconds":0,"kind":"meeting","job":"job_c","speaker":0,
      "title":"Planning","date":"2026-10-12T09:00:00","score":null}],
   "similar":[{"id":"v_40","label":"Voice 40","score":0.62,"named":false},{"id":"v_7","label":"Anna","score":0.41,"named":true}]}
  """#

  // feature: people.voices.samples
  @Test func readsAVoiceAndWhatItIsBuiltFrom() throws {
    let d = VoiceDetail(try J.parse(Data(Self.detailJSON.utf8)))
    #expect(d.id == "v_12" && d.voice.name == "Jan Novak" && d.voice.meetings == 2)
    // The voiceprint's newest first (a voice note has no date: last of them), then the meetings only linked.
    #expect(d.samples.map(\.source) == ["meeting:job_b:2", "meeting:job_a:1", "telegram:own1.ogg", "meeting:job_c:0"])
    #expect(d.inVoiceprint == 3)
    #expect(d.similar.map(\.id) == ["v_40", "v_7"] && d.similar[0].similarity == 0.62 && d.similar[1].named)
    let note = try #require(d.samples.first { $0.isVoiceNote })
    #expect(VoiceSamples.title(note) == "Telegram voice note")
    #expect(VoiceSamples.title(d.samples[0]) == "Recording", "an untitled meeting")
    #expect(VoiceSamples.title(d.samples[1]) == "Weekly sync")
    #expect(VoiceSamples.caption(d.samples[0]).hasSuffix("2:00 · 82% match"))
    #expect(VoiceSamples.caption(d.samples[1]).hasSuffix("4:26 · confirmed"))
    #expect(VoiceSamples.caption(d.samples[3]).hasSuffix("linked only"))
  }

  // feature: people.voices.samples, people.voices.sample_not, people.voices.sample_split, people.voices.sample_move
  /// Only what the voiceprint holds can be split off or moved, and nothing off a voice of one sample; a voice note
  /// has no meeting to hear or open.
  @Test func whatEachSampleOffers() throws {
    let d = VoiceDetail(try J.parse(Data(Self.detailJSON.utf8)))
    #expect(VoiceSamples.actions(d.samples[0], inVoiceprint: 3) == [.listen, .openMeeting, .notThem, .split, .move])
    #expect(VoiceSamples.actions(d.samples[2], inVoiceprint: 3) == [.notThem, .split, .move])
    #expect(VoiceSamples.actions(d.samples[3], inVoiceprint: 3) == [.listen, .openMeeting, .notThem])
    #expect(VoiceSamples.actions(d.samples[0], inVoiceprint: 1) == [.listen, .openMeeting, .notThem])
  }

  // feature: people.voices.merge, people.voices.not_same, people.voices.sample_move
  /// The voices to pick: alike first (most alike on top), then you, then everyone named A to Z; never the voice itself,
  /// and an unnamed voice only when it sounds alike.
  @Test func theVoicesToPick() {
    let voices = [VoiceInfo(id: "v_12", name: "Jan Novak", label: "Jan Novak", meetings: 2, lastSeen: nil),
                  VoiceInfo(id: "v_owner", name: "Alex", owner: true, label: "Alex", meetings: 9, lastSeen: nil),
                  VoiceInfo(id: "v_7", name: "Anna", label: "Anna", meetings: 3, lastSeen: nil),
                  VoiceInfo(id: "v_3", name: "Ben", label: "Ben", meetings: 1, lastSeen: nil),
                  VoiceInfo(id: "v_9", name: nil, label: "Voice 9", meetings: 1, lastSeen: nil)]
    let similar = [VoiceChoice(id: "v_7", label: "Anna", named: true, similarity: 0.41), VoiceChoice(id: "v_40", label: "Voice 40", named: false, similarity: 0.62),
                   VoiceChoice(id: "v_12", label: "Jan Novak", named: true, similarity: 0.99)]
    let c = VoiceSamples.choices(voice: "v_12", voices: voices, similar: similar)
    #expect(c.map(\.id) == ["v_40", "v_7", "v_owner", "v_3"])
    #expect(c[1].meetings == 3 && c[1].similarity == 0.41, "an alike voice known by name keeps its meetings")
    #expect(VoiceSamples.subtitle(c[1]) == "Sounds 41% alike · 3 meetings")
    #expect(VoiceSamples.name(c[2]) == "You")
  }

  // feature: people.voices.sample_not, people.voices.sample_split, people.voices.sample_move, people.voices.merge,
  // feature: people.voices.not_same, people.voices.person_name
  @Test func theRequestsEachFixSends() {
    let not = NamingRequest.notSample(voice: "v_12", source: "meeting:job_a:1")
    #expect(not.post?.path == "api/v1/meetings/v1/voices/v_12/samples/meeting:job_a:1/not" && not.post?.body == [:])
    #expect(not.action == .not && not.voice == "v_12" && not.recording == nil)
    let split = NamingRequest.split(source: "meeting:job_a:1", from: "v_12", into: nil)
    #expect(split.post?.path == "api/v1/meetings/v1/voices/split" && split.post?.body == ["source": "meeting:job_a:1"])
    #expect(split.action == .other && split.voice == "v_12")
    #expect(NamingRequest.split(source: "s", from: "v_12", into: "v_7").person == "v_7")
    #expect(NamingRequest.merge(voice: "v_12", into: "v_7").post?.path == "api/v1/meetings/v1/voices/v_12/merge")
    #expect(NamingRequest.notVoice(voice: "v_12", person: "v_7").post?.body == ["person": "v_7"])
    #expect(NamingRequest.nameVoice(voice: "v_12", name: "Jan", personId: "p_jan").post?.path == "api/v1/meetings/v1/voices/v_12/name")
  }

  // feature: people.voices.samples, people.voices.hear
  /// A speaker's clips from one meeting are asked for as AAC in MP4, which AVPlayer plays.
  @Test func asksForASpeakersSample() async throws {
    let s = try #require(await GatewayClient(server: "https://gw.example.test", token: "t").speakerSample(recording: "rec 1", speaker: 2))
    #expect(s.url.absoluteString == "https://gw.example.test/api/v1/meetings/v1/recordings/rec%201/speakers/2/sample?format=m4a")
    #expect(s.headers["Authorization"] == "Bearer t")
    let demo = try #require(await DemoBackend(wordDelay: 0).speakerSample(recording: "rec_kickoff", speaker: 1))
    #expect(demo.url.isFileURL && FileManager.default.fileExists(atPath: demo.url.path))
  }

  // feature: people.voices.samples, people.voices.sample_not, people.voices.sample_split, people.voices.sample_move
  /// The demo server's voice: Marcus is built from his meeting and two voice notes; a sample said not to be him, or
  /// split off, leaves his voice, and a split makes a new voice that can be joined into another.
  @Test func theDemoAnswersTheFixes() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoNaming(.done)
    let d = try await demo.voiceDetail("v_marcus")
    #expect(d.voice.name == "Marcus Fairweather" && d.samples.count == 3 && d.inVoiceprint == 3)
    #expect(d.samples.first?.source == "meeting:rec_kickoff:1" && d.samples.first?.title == "Kick-off meeting")
    #expect(d.similar.map(\.id) == ["v_x", "v_ravi"])

    let not = try await demo.startNaming(.notSample(voice: "v_marcus", source: "telegram:marcus-1.ogg"))
    #expect(not.status == .done && not.kind == "not")
    let split = try await demo.startNaming(.split(source: "telegram:marcus-2.ogg", from: "v_marcus", into: nil))
    let new = try #require(split.result?.person)
    #expect(split.status == .done && new.hasPrefix("v_split") && split.asked?.voice == "v_marcus")
    #expect(try await demo.voiceDetail("v_marcus").samples.map(\.source) == ["meeting:rec_kickoff:1"])
    let joined = try await demo.startNaming(.merge(voice: new, into: "v_anna"))
    #expect(joined.status == .done && joined.result?.person == "v_anna", "a merge ends as the voice joined into")
    await #expect(throws: GatewayError.self) { try await demo.startNaming(.notSample(voice: "v_marcus", source: "telegram:nope.ogg")) }
  }

  // feature: people.voices.match_speakers
  @Test func matchSpeakersSaysWhenItFoundNobody() async {
    let demo = DemoBackend(wordDelay: 0)
    #expect(await demo.matchSpeakersNotice("rec_hiring") == nil)
    #expect(await demo.matchSpeakersNotice("rec_bank") == "No one to match from the transcript.")
    #expect(await demo.matchSpeakersNotice("rec_nope") != nil)
  }
}

@MainActor @Suite struct PersonVoiceActivityTests {
  let clock = FakeClock()
  let server = FakeNaming()

  func activity() -> NamingActivity {
    let clock = clock
    return NamingActivity(backend: server, autoHide: nil, now: { clock.now }, sleep: { s in clock.advance(s); await Task.yield() })
  }

  // feature: people.voices.sample_move
  /// A sample moved: split off as a new voice, then joined into the voice picked, before the change is over.
  @Test func moveSplitsThenJoins() async throws {
    let a = activity()
    await server.script(start: [VoiceTask(id: "vt-1", kind: "split", status: .running),
                                VoiceTask(id: "", status: .done, result: .init(person: "v_7", relabelled: 1))],
                        polls: ["vt-1": [VoiceTask(id: "vt-1", kind: "split", status: .done, result: .init(person: "v_new", relabelled: 1))]])
    let id = a.start(.split(source: "meeting:job_a:1", from: "v_12", into: "v_7"), label: "Weekly sync", optimistic: "Anna")
    #expect(NamingText.title(try #require(a.job(id))) == "Moving “Weekly sync” to Anna")
    await until { a.job(id)?.isDone == true }
    #expect(await server.asked == [.split(source: "meeting:job_a:1", from: "v_12", into: "v_7"), .merge(voice: "v_new", into: "v_7")])
    #expect(NamingText.title(try #require(a.job(id))) == "Moved “Weekly sync” to Anna")
    // On the person page it was moved from; never on a meeting's speakers.
    #expect(a.shown(person: "v_12", voices: ["v_12"]).map(\.id) == [id])
  }

  // feature: people.voices.sample_split, people.voices.sample_not, people.voices.not_same, people.voices.merge
  @Test func aPersonPagesChangesInTheirWords() async throws {
    let a = activity()
    // (The four may reach the server in any order: each gets the same answer.)
    let done = VoiceTask(id: "", status: .done, result: .init(person: "v_7"))
    await server.script(start: [done, done, done, done])
    let split = a.start(.split(source: "meeting:job_a:1", from: "v_12", into: nil), label: "Weekly sync", optimistic: "Jan")
    let not = a.start(.notSample(voice: "v_12", source: "meeting:job_b:2"), label: "Recording", optimistic: "Jan")
    let apart = a.start(.notVoice(voice: "v_12", person: "v_7"), label: "Anna", optimistic: "Jan")
    let merge = a.start(.merge(voice: "v_12", into: "v_7"), label: "Jan", optimistic: "Anna")
    await until { [split, not, apart, merge].allSatisfy { a.job($0)?.isDone == true } }
    #expect(NamingText.title(try #require(a.job(split))) == "Split off “Weekly sync” as a new voice")
    #expect(NamingText.title(try #require(a.job(not))) == "Removed Recording from this voice")
    #expect(NamingText.title(try #require(a.job(apart))) == "Jan and Anna are told apart")
    // A merge asked here shows on the page (one picked up from the server does not); it ends as the voice joined into.
    #expect(Set(a.shown(person: "v_12", voices: ["v_12"]).map(\.id)) == [split, not, apart, merge])
    #expect(a.job(merge)?.person == "v_7")
    // A voice-wide "not" leaves a meeting's speakers as they are.
    let detail = MeetingDetail(id: "job_b", title: "", start: nil, duration: nil, description: "", keyPoints: [], decisions: [], actions: [],
                               speakers: [.init(speaker: 2, label: "Jan", person: "v_12", named: true, owner: false, voice: "v_12")], place: nil, talk: [:])
    #expect(detail.showing(a.jobs, loadedAt: .distantPast).speakers[0].named)
  }

  // feature: people.voices.tap_speaker
  /// A speaker's name tapped: the steps while it is being changed, their page when named, else who they are.
  @Test func aTapOnASpeaker() async throws {
    let a = activity()
    let d = MeetingDetail(id: "rec_coffee", title: "", start: nil, duration: nil, description: "", keyPoints: [], decisions: [], actions: [],
                          speakers: [.init(speaker: 0, label: "Alex", person: "owner", named: true, owner: true),
                                     .init(speaker: 1, label: "Speaker 2", person: "v_12", named: false, owner: false, voice: "v_12"),
                                     .init(speaker: 2, label: "Anna", person: "v_7", named: true, owner: false, voice: "v_7")],
                          place: nil, talk: [:])
    #expect(a.tap(0, in: d) == .name)
    #expect(a.tap(1, in: d) == .name)
    #expect(a.tap(2, in: d) == .person(id: "v_7", name: "Anna"))
    #expect(a.tap(9, in: d) == nil)
    await server.script(start: [VoiceTask(id: "vt-5", status: .running)], polls: ["vt-5": [VoiceTask(id: "vt-5", status: .running)]])
    let id = a.start(.nameSpeaker(recording: "rec_coffee", speaker: 1, name: "Jan", personId: nil), label: "Speaker 2", optimistic: "Jan")
    #expect(a.tap(1, in: d) == .progress(job: id))
  }
}
