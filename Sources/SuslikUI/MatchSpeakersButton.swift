import SwiftUI
import SuslikKit

// feature: people.voices.match_speakers
/// "Match Speakers from the Transcript" under a meeting's speakers, on the Mac's People tab and the iPhone's: Meeting
/// Sync reads the transcript again for names and introductions and suggests who the unnamed voices are (the guesses
/// come with the meeting; SectionsBackend.matchSpeakersNotice says when it found nobody). `explanation` is the line
/// that says so under it.
public struct MatchSpeakersButton: View {
  let matching: Bool
  let disabled: Bool
  let action: () -> Void

  public init(matching: Bool, disabled: Bool = false, action: @escaping () -> Void) {
    self.matching = matching; self.disabled = disabled; self.action = action
  }

  public static var explanation: String {
    String(localized: "Suslik reads the transcript again for names and introductions, and suggests who the unnamed voices are.")
  }

  public var body: some View {
    Button(action: action) {
      if matching {
        Label("Matching Speakers…", systemImage: "text.magnifyingglass")
      } else {
        Label("Match Speakers from the Transcript", systemImage: "text.magnifyingglass")
      }
    }
    .disabled(matching || disabled)
    .accessibilityIdentifier("meeting.match")
  }
}
