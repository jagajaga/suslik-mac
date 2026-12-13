import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// A person's voice on the iPhone's person page (the shared PersonVoiceSection), on the demo backend: what Marcus's
/// voice is built from, and what each fix does to it.
@MainActor @Suite(.serialized) struct PersonVoicePhoneTests {
  /// What the page was asked to open, and whose steps to show.
  @MainActor final class Page {
    var opened: [String] = []
    var steps: [String] = []
  }

  static func until(_ what: () -> Bool) async {
    for _ in 0..<150 where !what() { try? await Task.sleep(for: .milliseconds(20)) }
  }

  static func model(_ page: Page) async -> (PersonVoiceModel, NamingActivity) {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoNaming(.done)
    let naming = NamingActivity(backend: demo, autoHide: nil)
    let m = PersonVoiceModel(voice: "v_marcus", naming: naming, backend: demo,
                             open: { page.opened.append($0) }, showSteps: { page.steps.append($0) })
    await m.load()
    return (m, naming)
  }

  // feature: people.voices.samples, people.voices.sample_not, people.voices.sample_split
  /// Marcus's voice is built from his meeting and two voice notes; his meeting opens from its sample, "Not Marcus" asks
  /// first, and a sample said not to be him or split off leaves his voice.
  @Test func samplesAndTheirFixes() async throws {
    let page = Page()
    let (m, naming) = await Self.model(page)
    let d = try #require(m.detail)
    #expect(d.samples.map(\.source) == ["meeting:rec_kickoff:1", "telegram:marcus-1.ogg", "telegram:marcus-2.ogg"])
    let meeting = d.samples[0]
    #expect(VoiceSamples.actions(meeting, inVoiceprint: d.inVoiceprint) == [.listen, .openMeeting, .notThem, .split, .move])

    m.act(.openMeeting, meeting, name: "Marcus")
    #expect(page.opened == ["meeting:rec_kickoff"])
    m.act(.notThem, d.samples[1], name: "Marcus")
    if case .not(let s, let name)? = m.alert { #expect(s.source == "telegram:marcus-1.ogg" && name == "Marcus") }
    else { Issue.record("Not Marcus asks first") }
    m.alert = nil

    m.notSample(d.samples[1], name: "Marcus")
    m.split(d.samples[2], name: "Marcus")
    await Self.until { naming.jobs.count == 2 && naming.jobs.allSatisfy { !$0.isRunning } }
    #expect(naming.jobs.allSatisfy { $0.isDone })
    await m.changed()
    #expect(m.detail?.samples.map(\.source) == ["meeting:rec_kickoff:1"])
    await Self.until { page.steps.count == 2 }
    #expect(Set(page.steps) == Set(naming.jobs.map(\.id)), "each fix shows its steps")
  }

  // feature: people.voices.merge, people.voices.not_same, people.voices.sample_move
  /// The voices to pick: the ones that sound alike first, never Marcus himself. "Same Voice As…" opens the voice that
  /// remains; "Not the Same As…" and moving a sample leave this page where it is.
  @Test func pickingAnotherVoice() async throws {
    let page = Page()
    let (m, naming) = await Self.model(page)
    m.pick(.merge)
    #expect(m.sheet == .pick(.merge))
    await m.loadChoices()
    let choices = try #require(m.choices)
    #expect(choices.first?.id == "v_x" && !choices.contains { $0.id == "v_marcus" })
    let anna = try #require(choices.first { $0.id == "v_anna" })

    let sample = try #require(m.detail?.samples.last)
    m.picked(anna, for: .move(sample), name: "Marcus")
    #expect(m.sheet == nil)
    m.picked(anna, for: .notSame, name: "Marcus")
    await Self.until { naming.jobs.count == 2 && naming.jobs.allSatisfy { !$0.isRunning } }
    #expect(naming.jobs.map(\.request) == [.split(source: sample.source, from: "v_marcus", into: "v_anna"),
                                          .notVoice(voice: "v_marcus", person: "v_anna")])
    #expect(naming.jobs.allSatisfy { $0.isDone })
    await m.changed()
    #expect(page.opened.isEmpty)
    #expect(m.detail?.samples.contains { $0.source == sample.source } == false, "the moved sample left Marcus")

    m.picked(anna, for: .merge, name: "Marcus")
    await Self.until { naming.jobs.count == 3 && !naming.jobs[2].isRunning }
    #expect(naming.jobs[2].request == .merge(voice: "v_marcus", into: "v_anna"))
    await m.changed()
    #expect(page.opened == ["person:v_anna"], "the voice that remains")
  }

  // feature: people.voices.person_name
  /// "This Voice Is Someone Else…" is the speaker picker on the voice: the name picked goes to all its meetings.
  @Test func namingTheVoice() async throws {
    let page = Page()
    let (m, naming) = await Self.model(page)
    let speaker = try #require(m.speaker(name: "Marcus"))
    #expect(speaker.person == "v_marcus")
    m.sheet = .name
    m.named(.newName("Mark Fairweather"), name: "Marcus")
    #expect(m.sheet == nil)
    let job = try #require(naming.jobs.first)
    #expect(job.request == VoicesToName.request(voice: "v_marcus", choice: .newName("Mark Fairweather")))
    #expect(job.request.post?.path == "api/v1/meetings/v1/voices/v_marcus/name")
  }
}
