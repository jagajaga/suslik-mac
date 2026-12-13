import Foundation
import Testing
@testable import SuslikKit

/// "Change…" on a meeting's speaker (feature: meetings.speaker_change): what the picker offers, the one request every
/// choice makes (this speaker of this meeting, never the voice everywhere, never a merge: those add a name to someone's
/// aliases), and what the row shows while Meeting Sync relabels.
// feature: meetings.speaker_change
@MainActor @Suite struct SpeakerChangeTests {
  static let named = MeetingDetail.Speaker(speaker: 1, label: "Marcus Fairweather", person: "p_marcus", named: true, owner: false, voice: "v_marcus")
  static let owner = MeetingDetail.Speaker(speaker: 0, label: "Alex", person: "owner", named: true, owner: true)
  static let unnamed = MeetingDetail.Speaker(speaker: 2, label: "Speaker 3", person: "v_9", named: false, owner: false, voice: "v_9",
                                             guess: .init(name: "Jan Novak", confidence: 0.82, evidence: nil, personId: "p_jan"))
  static let people = [PersonEntry(id: "p_marcus", name: "Marcus Fairweather", meetings: 4, lastSeen: nil),
                       PersonEntry(id: "p_anna", name: "Anna Berg", meetings: 2, lastSeen: nil),
                       PersonEntry(id: "v_ravi", name: "Ravi", meetings: 1, lastSeen: nil)]

  @Test func everyChoiceIsThisSpeakerOfThisMeetingOnly() {
    let choices: [SpeakerChange.Choice] = [.person(id: "p_anna", name: "Anna Berg"), .person(id: "v_ravi", name: "Ravi"), .me,
                                           .newName("  Dana   Lee "), .unknown]
    let asked = choices.map { SpeakerChange.request(recording: "rec_kickoff", speaker: 1, choice: $0) }
    #expect(asked == [
      .nameSpeaker(recording: "rec_kickoff", speaker: 1, name: "Anna Berg", personId: "p_anna"),
      .nameSpeaker(recording: "rec_kickoff", speaker: 1, name: "Ravi", personId: nil),        // a voice id is not a person id
      .nameSpeaker(recording: "rec_kickoff", speaker: 1, name: "me", personId: nil),
      .nameSpeaker(recording: "rec_kickoff", speaker: 1, name: "Dana Lee", personId: nil),
      .nameSpeaker(recording: "rec_kickoff", speaker: 1, name: "", personId: nil),
    ])
    for r in asked {
      #expect(r.post?.path == "api/v1/meetings/v1/recordings/rec_kickoff/speakers/1/name")
      #expect(r.voice == nil)                                                          // never the voice in all its meetings
    }
    #expect(SpeakerChange.request(recording: "r", speaker: 0, choice: .newName(String(repeating: "x", count: 99))).name?.count == 80)
  }

  @Test func aNamedSpeakerIsOfferedEveryoneElseYouAndUnknown() {
    let o = SpeakerChange.options(for: Self.named, query: "", found: Self.people)
    #expect(o.map(\.kind) == [.person, .person, .me, .unknown])
    #expect(o.map(\.title) == ["Anna Berg", "Ravi", "You", "Someone Else / Unknown"])          // not who it already is
    #expect(o.last?.subtitle == "Not Marcus Fairweather, and nobody you can name")
  }

  @Test func theOwnerCanBeSomeoneElse() {
    let o = SpeakerChange.options(for: Self.owner, query: "", found: Self.people)
    #expect(!o.contains { $0.kind == .me } && o.contains { $0.kind == .unknown })
    #expect(o.filter { $0.kind == .person }.count == 3)
  }

  @Test func anUnnamedSpeakerGetsItsGuessFirstAndNoUnknown() {
    let o = SpeakerChange.options(for: Self.unnamed, query: "", found: Self.people)
    #expect(o.first?.kind == .likely && o.first?.choice == .person(id: "p_jan", name: "Jan Novak"))
    #expect(o.first?.subtitle == "82% sure from the transcript")
    #expect(!o.contains { $0.kind == .unknown } && o.contains { $0.kind == .me })
  }

  @Test func aTypedNameThatNobodyHasIsANewPerson() {
    let found = [PersonEntry(id: "p_dana", name: "Dana Leeds", meetings: 0, lastSeen: nil)]
    let o = SpeakerChange.options(for: Self.named, query: " Dana  Lee", found: found)
    #expect(o.map(\.kind) == [.person, .newName, .me, .unknown])
    #expect(o[1].choice == .newName("Dana Lee") && o[1].title == "New Person “Dana Lee”")
    // Typed exactly as someone found: that person, no second "new" one.
    #expect(!SpeakerChange.options(for: Self.named, query: "anna berg", found: Self.people).contains { $0.kind == .newName })
    // Nor a "new" person by the speaker's own name.
    #expect(!SpeakerChange.options(for: Self.named, query: "Marcus Fairweather", found: []).contains { $0.kind == .newName })
  }

  @Test func theRowSaysTheChoiceAtOnceAndUnknownUnnamesIt() async throws {
    let clock = FakeClock(), server = FakeNaming()
    let a = NamingActivity(backend: server, autoHide: nil, now: { clock.now }, sleep: { s in clock.advance(s); await Task.yield() })
    let detail = MeetingDetail(id: "rec_kickoff", title: "Kick-off", start: nil, duration: nil, description: "", keyPoints: [], decisions: [],
                               actions: [], speakers: [Self.owner, Self.named], place: nil, talk: [:])
    await server.script(start: [NamingActivityTests.task("vt-u", .running), NamingActivityTests.task("vt-m", .running)],
                        polls: ["vt-u": [NamingActivityTests.task("vt-u", .running)], "vt-m": [NamingActivityTests.task("vt-m", .running)]])
    let loaded = clock.now
    let choice = SpeakerChange.Choice.unknown
    let id = a.start(SpeakerChange.request(recording: "rec_kickoff", speaker: 1, choice: choice), label: "Marcus Fairweather",
                     optimistic: SpeakerChange.shownAs(choice, speaker: 1))
    let row = detail.showing(a.jobs, loadedAt: loaded).speakers[1]
    #expect(row.label == "Speaker 2" && !row.named && row.unnamed)
    let j = try #require(a.job(id))
    #expect(j.isUnknown && j.who == "Speaker 2" && NamingText.title(j) == "Marking Marcus Fairweather as someone else")
    #expect(!j.canUndo)
    // "You" on the other row: the owner at once.
    let me = a.start(SpeakerChange.request(recording: "rec_kickoff", speaker: 0, choice: .person(id: "p_anna", name: "Anna Berg")),
                     label: "You", optimistic: "Anna Berg")
    let first = detail.showing(a.jobs, loadedAt: loaded).speakers[0]
    #expect(first.label == "Anna Berg" && !first.owner && first.named && a.job(me)?.isUnknown == false)
  }
}
