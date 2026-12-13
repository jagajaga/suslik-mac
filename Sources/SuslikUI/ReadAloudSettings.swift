import AVFoundation
import SwiftUI
import SuslikKit

/// Plays voice samples: one at a time, the row that plays shows it.
@MainActor @Observable
public final class SamplePlayer: NSObject, AVAudioPlayerDelegate {
  public static let shared = SamplePlayer()
  public private(set) var playing: String?
  public private(set) var loading: String?
  @ObservationIgnored private var player: AVAudioPlayer?
  @ObservationIgnored private let speech = AVSpeechSynthesizer()

  public func play(_ id: String, data: () async throws -> Data) async throws {
    stop()
    loading = id
    defer { if loading == id { loading = nil } }
    let d = try await data()
    let p = try AVAudioPlayer(data: d)
    p.delegate = self
    player = p
    playing = id
    Platform.startPlayback()
    p.play()
  }

  public func speak(_ text: String) {
    stop()
    let u = AVSpeechUtterance(string: text)
    if let v = AVSpeechSynthesisVoice(language: nil) { u.voice = v }
    Platform.startPlayback()
    speech.speak(u)
  }

  public func stop() {
    player?.stop(); player = nil; playing = nil
    if speech.isSpeaking { speech.stopSpeaking(at: .immediate) }
  }

  public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor in SamplePlayer.shared.playing = nil }
  }
}

// feature: chat.read_aloud, settings.read_aloud
/// Settings ▸ Read Aloud, on both Apple apps: ElevenLabs through the server (its voices, each heard with a tap, and
/// today's characters) or the device's own voice. The sections only: the Mac puts them in a Form, the iPhone in a List.
public struct ReadAloudSettings: View {
  let backend: Backend
  @Bindable private var prefs = Prefs.shared
  @State private var player = SamplePlayer.shared
  @State private var info: TTSInfo?
  @State private var loading = true
  @State private var error: String?

  public init(backend: Backend) { self.backend = backend }

  public var body: some View {
    Group {
      Section {
        Picker("Voice", selection: $prefs.readAloud.engine) {
          Text("ElevenLabs").tag(TTSEngine.elevenLabs)
          Text("System voice").tag(TTSEngine.system)
        }
        #if os(macOS)
        .pickerStyle(.radioGroup)
        #else
        .pickerStyle(.inline)
        .labelsHidden()
        #endif
      } footer: {
        Text("ElevenLabs reads answers in a natural voice, Russian and English alike, through your server. Without a connection, or if it fails, the \(Platform.deviceKind)'s own voice reads instead.")
          .font(.caption).foregroundStyle(.secondary)
      }
      if prefs.readAloud.engine == .elevenLabs {
        Section {
          if let info, !info.voices.isEmpty {
            ForEach(info.voices) { v in voiceRow(v, chosen: prefs.readAloud.voice(in: info) == v.id) }
          }
          LoadState(loading: loading && info == nil, error: error) { await load() }
        } header: {
          Text("ElevenLabs voice")
        } footer: {
          if let info, info.limits.perDay > 0 {
            VStack(alignment: .leading, spacing: 4) {
              Text(Self.hearHint).font(.caption).foregroundStyle(.secondary)
              ProgressView(value: info.usedFraction)
              Text("Today: \(info.usedToday.formatted()) of \(info.limits.perDay.formatted()) characters")
                .font(.caption).foregroundStyle(.secondary).monospacedDigit()
            }
          }
        }
      } else {
        Section {
          #if os(macOS)
          HStack {
            Button("Hear a Sample") { player.speak(String(localized: "This is how I read answers aloud.")) }
            Spacer()
            Button("Spoken Content Settings…") {
              if let url = URL(string: "x-apple.systempreferences:com.apple.Accessibility-Settings.extension?SpokenContent") { Platform.open(url) }
            }
          }
          #else
          Button("Hear a Sample") { player.speak(String(localized: "This is how I read answers aloud.")) }
          #endif
        } footer: {
          Text(Self.systemVoiceHint).font(.caption).foregroundStyle(.secondary)
        }
      }
    }
    .task { await load() }
    .onDisappear { player.stop() }
  }

  #if os(macOS)
  static let hearHint = String(localized: "Click a voice to hear it.")
  static let systemVoiceHint = String(localized: "The voice, its speed and language are set in System Settings ▸ Accessibility ▸ Spoken Content.")
  #else
  static let hearHint = String(localized: "Tap a voice to hear it.")
  static let systemVoiceHint = String(localized: "The voice, its speed and language are set in Settings ▸ Accessibility ▸ Spoken Content.")
  #endif

  private func voiceRow(_ v: TTSInfo.Voice, chosen: Bool) -> some View {
    Button { pick(v) } label: {
      HStack(spacing: 10) {
        Image(systemName: chosen ? "checkmark.circle.fill" : "circle")
          .font(.title3).foregroundStyle(chosen ? Color.accentColor : .secondary)
        VStack(alignment: .leading, spacing: 1) {
          Text(v.name)
          Text(v.description).font(.caption).foregroundStyle(.secondary)
        }
        Spacer()
        if player.loading == v.id { ProgressView().controlSize(.small) }
        else { Image(systemName: player.playing == v.id ? "speaker.wave.2.fill" : "speaker.wave.2").foregroundStyle(.secondary) }
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(chosen ? .isSelected : [])
  }

  private func pick(_ v: TTSInfo.Voice) {
    prefs.readAloud.voiceId = v.id
    prefs.readAloud.voiceName = v.name
    if player.playing == v.id { player.stop(); return }
    Task {
      do {
        try await player.play(v.id) { try await backend.ttsPreview(voice: v.id) }
        if let i = try? await backend.ttsInfo() { info = i }  // today's count went up
      } catch { self.error = settingsMessage(error) }
    }
  }

  private func load() async {
    loading = true
    error = nil
    defer { loading = false }
    do { info = try await backend.ttsInfo(); error = nil }
    catch { self.error = String(localized: "ElevenLabs is not available: \(settingsMessage(error))") }
  }
}
