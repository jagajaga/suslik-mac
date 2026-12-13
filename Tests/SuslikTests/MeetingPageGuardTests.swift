import Foundation
import Testing
@testable import SuslikKit
@testable import SuslikUI

/// The meeting page and Voices to Name are one set of components on the Mac and the iPhone (feature: meetings.recording):
/// one transcript (MeetingTranscript), one player (AudioPlayer and PlayerBar, which also plays a speaker's sample), one
/// speaker picker (SpeakerChangePicker) and one Voices to Name list. Neither app builds its own copy.
@Suite struct MeetingPageGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  /// The apps' own code (the Mac's and the iPhone's), path → text.
  static func apps() throws -> [String: String] {
    var out: [String: String] = [:]
    for rel in ["Sources/Suslik", "iOS/App"] {
      let dir = root.appendingPathComponent(rel)
      for u in FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil)?.compactMap({ $0 as? URL }) ?? [] where u.pathExtension == "swift" {
        out["\(rel)/\(u.lastPathComponent)"] = try String(contentsOf: u, encoding: .utf8)
      }
    }
    return out
  }

  @Test func onePageOfComponents() throws {
    let apps = try Self.apps()
    let mac = try #require(apps["Sources/Suslik/MeetingsView.swift"])
    let phone = try #require(apps["iOS/App/MeetingScreen.swift"])
    for (name, page) in [("the Mac's meeting page", mac), ("the iPhone's meeting page", phone)] {
      #expect(page.contains("MeetingTranscript("), "\(name) draws no shared transcript")
      #expect(page.contains("PlayerBar("), "\(name) has no shared player")
      #expect(page.contains("SpeakerChangePicker("), "\(name) asks who a speaker is with its own sheet")
    }
    for (file, text) in apps {
      // A transcript is drawn from its turns in one place only.
      #expect(!text.contains("ForEach(detail.turns)") && !text.contains("ForEach(d.turns)"), "\(file) draws its own transcript: use MeetingTranscript")
      // Recordings and samples play through the one AudioPlayer.
      #expect(!text.contains("AVPlayer("), "\(file) plays audio with its own player: use AudioPlayer")
      #expect(!text.contains("struct TranscriptTab") && !text.contains("struct RecordingScreen") && !text.contains("enum SpeakerTalk") && !text.contains("struct SpeakerSample"), "\(file) keeps its own copy of a shared view")
      #expect(!text.contains("struct VoicesToName"), "\(file) keeps its own Voices to Name: use SuslikUI's")
    }
    // feature: people.voices.to_name
    #expect(apps.values.contains { $0.contains("VoicesToName(sections:") }, "the Mac's People shows no shared Voices to Name")
    #expect(apps["iOS/App/PeopleScreen.swift"]?.contains("VoicesToName(") == true, "the iPhone's People shows no shared Voices to Name")
  }

  // feature: meetings.transcript
  /// The line playing: the last one started by then; none before the first or at the start.
  @Test func theLinePlaying() {
    var d = MeetingDetail(id: "r", title: "", start: nil, duration: 60, description: "", keyPoints: [], decisions: [], actions: [], speakers: [],
                          place: nil, talk: [:])
    d.turns = [.init(index: 0, speaker: 0, start: 4, end: 8, text: "a"), .init(index: 1, speaker: 1, start: 9, end: 12, text: "b")]
    #expect(MeetingTranscript.line(in: d, at: 0) == nil)
    #expect(MeetingTranscript.line(in: d, at: 2) == nil)
    #expect(MeetingTranscript.line(in: d, at: 4) == 0)
    #expect(MeetingTranscript.line(in: d, at: 8.9) == 0)
    #expect(MeetingTranscript.line(in: d, at: 9) == 1)
    #expect(MeetingTranscript.line(in: d, at: 59) == 1)
  }

  // feature: meetings.people
  /// A speaker's talk time, as the People tabs show it on both apps.
  @Test func aSpeakersTalkLine() {
    let d = MeetingDetail(id: "r", title: "T", start: nil, duration: nil, description: "", keyPoints: [], decisions: [], actions: [],
                          speakers: [], place: nil, talk: [0: 601, 1: 349])
    #expect(d.talkLine(0) == "Spoke 10:01 · 63%")
    #expect(d.talkLine(2) == "Spoke 0:00 · 0%")
    let guessed = MeetingDetail.Speaker(speaker: 1, label: "Speaker 2", person: nil, named: false, owner: false,
                                        guess: .init(name: "Jan", confidence: 0.82, evidence: nil, personId: nil))
    #expect(d.speakerLine(guessed) == "Spoke 5:49 · 37% · 82% sure")
    #expect(RecordingTab.allCases.map(\.title) == ["Summary", "Transcript", "People", "Notes"])
  }

  /// Naming a voice of Voices to Name names it everywhere (`/v1/voices/<id>/name`), never one meeting's speaker.
  // feature: people.voices.to_name
  @Test func aVoicesPickNamesTheVoice() {
    #expect(VoicesToName.request(voice: "v_7", choice: .person(id: "p_jan", name: "Jan Novak"))
              == .nameVoice(voice: "v_7", name: "Jan Novak", personId: "p_jan"))
    #expect(VoicesToName.request(voice: "v_7", choice: .person(id: "v_anna", name: "Anna Kovacs"))
              == .nameVoice(voice: "v_7", name: "Anna Kovacs", personId: nil), "a named voice is found by its name")
    #expect(VoicesToName.request(voice: "v_7", choice: .me) == .nameVoice(voice: "v_7", name: "me", personId: nil))
    #expect(VoicesToName.request(voice: "v_7", choice: .newName("  Person   C ")) == .nameVoice(voice: "v_7", name: "Person C", personId: nil))
    #expect(VoicesToName.request(voice: "v_7", choice: .unknown) == nil)
  }
}
