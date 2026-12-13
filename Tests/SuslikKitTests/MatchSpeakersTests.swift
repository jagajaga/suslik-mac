import Foundation
import Testing
@testable import SuslikKit

/// Match Speakers on the Mac and the iPhone (feature: people.voices.match_speakers): Meeting Sync reads the transcript again and
/// guesses who the unnamed speakers are.
@Suite struct MatchSpeakersTests {
  @Test func matchSpeakersGuessesTheUnnamed() async throws {
    let demo = DemoBackend()
    let before = try await demo.recording("rec_hiring")
    #expect(before.speakers.first { $0.speaker == 1 }?.guess == nil)
    #expect(try await demo.matchSpeakers("rec_hiring") == 1)
    let after = try await demo.recording("rec_hiring")
    let s = try #require(after.speakers.first { $0.speaker == 1 })
    #expect(s.unnamed && s.guess?.name == "Person C" && s.guess?.confidence == 0.74)
    // A meeting whose voices are all named matches nobody.
    #expect(try await demo.matchSpeakers("rec_bank") == 0)
  }
}
