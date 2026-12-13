import Foundation
import Testing
@testable import SuslikKit

/// Voices to Name on the Mac and the iPhone (feature: people.voices): a voice's sample made playable, and a voice as
/// the speaker picker's speaker.
@Suite struct VoicesToNameTests {
  static func folder() throws -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("voice-clip-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
  }

  // MARK: voice samples (feature: people.voices)

  @Test func tellsTheSampleFormatByItsHeader() {
    #expect(VoiceClip.isOgg(Data("OggS\u{0}\u{2}".utf8)))
    #expect(!VoiceClip.isOgg(Data("RIFF....WAVE".utf8)))
    #expect(VoiceClip.fileExtension(of: Data("RIFF....WAVEfmt ".utf8)) == "wav")
    #expect(VoiceClip.fileExtension(of: Data([0, 0, 0, 0x20]) + Data("ftypM4A ".utf8)) == "m4a")
    #expect(VoiceClip.fileExtension(of: Data("ID3\u{3}".utf8)) == "mp3")
    #expect(VoiceClip.fileExtension(of: Data([0xFF, 0xFB, 0x90, 0])) == "mp3")
    #expect(VoiceClip.fileExtension(of: Data("caff".utf8)) == "caf")
  }

  /// What AVFoundation reads itself (the demo's WAV, or an M4A if the server's format changes) is played as it came.
  @Test func keepsAPlayableSampleAsItCame() async throws {
    let dir = try Self.folder()
    let wav = try #require(DemoSections.audio("clip-test-\(UUID().uuidString)", seconds: 1))
    let url = try await VoiceClip.playable(AudioSource(url: wav), key: "v/7", folder: dir)
    #expect(url.deletingLastPathComponent().standardizedFileURL == dir.standardizedFileURL)
    #expect(url.lastPathComponent == "v_7.wav", "the key is made a safe file name")
    #expect(try Data(contentsOf: url) == Data(contentsOf: wav))
  }

  /// Meeting Sync's sample is Ogg Opus, which AVFoundation can't open: decoded here to a .caf it plays.
  @Test func decodesAnOggSample() async throws {
    let dir = try Self.folder()
    let wav = try #require(DemoSections.audio("clip-ogg-\(UUID().uuidString)", seconds: 1))
    let ogg = dir.appendingPathComponent("in.ogg")
    _ = try OggOpus.encode(from: wav, to: ogg)
    let bytes = try Data(contentsOf: ogg)
    let url = try await VoiceClip.playable(AudioSource(url: URL(string: "https://example.com/v1/voices/v_7/sample")!), key: "v_7", folder: dir) { s in
      #expect(s.url.path == "/v1/voices/v_7/sample")
      return bytes
    }
    #expect(url.pathExtension == "caf")
    #expect(FileManager.default.fileExists(atPath: url.path))
    #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("v_7.ogg").path), "the download is not kept")
  }

  @Test func saysWhenThereIsNoSample() async throws {
    let dir = try Self.folder()
    await #expect(throws: VoiceClip.Failure.notFound) {
      _ = try await VoiceClip.playable(AudioSource(url: URL(string: "https://example.com/x")!), key: "v", folder: dir) { _ in Data() }
    }
    await #expect(throws: VoiceClip.Failure.unreadable) {
      _ = try await VoiceClip.playable(AudioSource(url: URL(string: "https://example.com/x")!), key: "v", folder: dir) { _ in Data("OggSbroken".utf8) }
    }
  }

  /// The demo has voices to name (Voices to Name's captures): Voice 7, likely Jan Novak, and Voice 9.
  @Test func theDemoHasVoicesToName() async throws {
    let voices = try await DemoBackend().unknownVoices()
    #expect(voices.map(\.label) == ["Voice 7", "Voice 9"])
    #expect(voices.first?.suggestions.first?.name == "Jan Novak")
  }

  /// A voice's sample is asked for as AAC in MP4, which AVPlayer plays (the server's default is Ogg Opus).
  @Test func asksForASampleAVPlayerPlays() async throws {
    let s = try #require(await GatewayClient(server: "https://gw.example.test", token: "t").voiceSample("v_7"))
    #expect(s.url.absoluteString == "https://gw.example.test/api/v1/meetings/v1/voices/v_7/sample?format=m4a")
    #expect(s.headers["Authorization"] == "Bearer t")
  }

  /// The demo server has a sample for a voice, as the gateway's proxy path names it.
  @Test func theDemoHasAVoiceSample() async throws {
    let demo = DemoBackend()
    let s = try #require(await demo.voiceSample("v_jan"))
    #expect(s.url.isFileURL && FileManager.default.fileExists(atPath: s.url.path))
  }

  /// A voice of Voices to Name as the speaker picker's speaker: unnamed, its top suggestion likely, no certainty claimed
  /// (a voice match is not the transcript's "% sure").
  @Test func aVoiceAsThePickersSpeaker() {
    let v = VoiceInfo(id: "v_jan", name: nil, label: "Voice 7", meetings: 3, lastSeen: nil,
                      suggestions: [.init(name: "Jan Novak", personId: "p_jan", score: 0.78, why: "Addressed as Jan in 2 meetings")])
    let s = MeetingDetail.Speaker(voice: v)
    #expect(s.unnamed && s.label == "Voice 7" && s.voice == "v_jan")
    #expect(s.guess == MeetingDetail.Guess(name: "Jan Novak", confidence: nil, evidence: "Addressed as Jan in 2 meetings", personId: "p_jan"))
    #expect(MeetingDetail.Speaker(voice: VoiceInfo(id: "v_x", name: nil, label: "Voice 9", meetings: 1, lastSeen: nil)).guess == nil)
  }
}
