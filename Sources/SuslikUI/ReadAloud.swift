import AVFoundation
import SwiftUI
import SuslikKit

// feature: chat.read_aloud
/// Read aloud (Android SusReadAloud): one reply at a time, in the server's voice (POST /api/v1/tts, MP3), or the device's
/// own voice when the server refuses (not the owner, the day's limit, no key, offline). Play, pause, stop, progress.
@MainActor @Observable
public final class ReadAloud: NSObject {
  public static let shared = ReadAloud()

  public enum Phase: Equatable { case idle, loading, playing, paused }

  public private(set) var phase: Phase = .idle
  /// The reply being read: chat and message id.
  public private(set) var chatId: Int64 = 0
  public private(set) var messageId: Int64 = 0
  /// How far it got, 0...1.
  public private(set) var progress: Double = 0
  /// Read by the device's own voice (the server's was refused): said in the row's help.
  public private(set) var usingSystemVoice = false

  @ObservationIgnored private var player: AVAudioPlayer?
  @ObservationIgnored private let speech = AVSpeechSynthesizer()
  @ObservationIgnored private var spokenLength = 1
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var loading: Task<Void, Never>?

  override init() {
    super.init()
    speech.delegate = self
  }

  public func phase(of m: Message) -> Phase { m.chatId == chatId && m.id == messageId ? phase : .idle }

  /// The button: start, pause, resume (while loading: cancel).
  public func toggle(_ m: Message, backend: Backend) {
    switch phase(of: m) {
    case .idle: start(m, backend: backend)
    case .loading: stop()
    case .playing: pause()
    case .paused: resume()
    }
  }

  public func start(_ m: Message, backend: Backend) {
    stop()
    chatId = m.chatId; messageId = m.id
    phase = .loading
    progress = 0
    let text = Markdown.speechText(m.text)
    // Settings ▸ Read Aloud: the device's own voice, or ElevenLabs in the chosen voice.
    let choice = Prefs.shared.readAloud
    if choice.engine == .system { speakWithMac(text); return }
    loading = Task {
      do {
        let data = try await backend.speech(chatId: m.chatId, messageId: m.id, voice: choice.voiceId)
        guard !Task.isCancelled, self.messageId == m.id else { return }
        let p = try AVAudioPlayer(data: data, fileTypeHint: AVFileType.mp3.rawValue)
        p.delegate = self
        Platform.startPlayback()
        p.prepareToPlay()
        player = p
        usingSystemVoice = false
        p.play()
        phase = .playing
        startTimer()
      } catch {
        guard !Task.isCancelled, self.messageId == m.id else { return }
        speakWithMac(text)
      }
    }
  }

  private func speakWithMac(_ text: String) {
    guard !text.isEmpty else { stop(); return }
    usingSystemVoice = true
    let u = AVSpeechUtterance(string: text)
    let cyrillic = text.unicodeScalars.contains { (0x400...0x4FF).contains($0.value) }
    u.voice = AVSpeechSynthesisVoice(language: cyrillic ? "ru-RU" : nil)
    spokenLength = max(1, (text as NSString).length)
    Platform.startPlayback()
    speech.speak(u)
    phase = .playing
  }

  public func pause() {
    if let player { player.pause() } else { speech.pauseSpeaking(at: .word) }
    phase = .paused
  }

  public func resume() {
    if let player { player.play() } else { speech.continueSpeaking() }
    phase = .playing
  }

  public func stop() {
    loading?.cancel(); loading = nil
    timer?.invalidate(); timer = nil
    player?.stop(); player = nil
    if speech.isSpeaking { speech.stopSpeaking(at: .immediate) }
    phase = .idle
    progress = 0
    messageId = 0; chatId = 0
  }

  private func startTimer() {
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { _ in
      MainActor.assumeIsolated {
        guard let p = ReadAloud.shared.player, p.duration > 0 else { return }
        ReadAloud.shared.progress = p.currentTime / p.duration
      }
    }
  }
}

extension ReadAloud: AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
  public nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor in ReadAloud.shared.stop() }
  }

  public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, willSpeakRangeOfSpeechString range: NSRange, utterance: AVSpeechUtterance) {
    let end = range.location + range.length
    Task { @MainActor in
      let r = ReadAloud.shared
      r.progress = min(1, Double(end) / Double(r.spokenLength))
    }
  }

  public nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
    Task { @MainActor in if ReadAloud.shared.player == nil, ReadAloud.shared.phase != .loading { ReadAloud.shared.stop() } }
  }
}

/// The read-aloud button: play / pause, a ring for how far it got (a turning arc while the voice loads), Stop in its
/// menu and on Option-click.
public struct ReadAloudButton: View {
  let message: Message
  let backend: Backend

  public init(message: Message, backend: Backend) { self.message = message; self.backend = backend }
  private var reader: ReadAloud { .shared }

  public var body: some View {
    let phase = reader.phase(of: message)
    Button {
      if Platform.optionKeyDown, phase != .idle { reader.stop() } else { reader.toggle(message, backend: backend) }
    } label: {
      ZStack {
        if phase != .idle {
          Circle().stroke(Color.accentColor.opacity(0.2), lineWidth: 2)
          if phase == .loading {
            ProgressView().controlSize(.mini)
          } else {
            Circle().trim(from: 0, to: reader.progress).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, lineCap: .round))
              .rotationEffect(.degrees(-90))
          }
        }
        if phase != .loading {
          Image(systemName: phase == .playing ? "pause.fill" : phase == .paused ? "play.fill" : "speaker.wave.2")
            .foregroundStyle(phase == .idle ? Color.secondary : Color.accentColor)
            .font(phase == .idle ? .body : .caption)
        }
      }
      .frame(width: 20, height: 20)
    }
    .help(help(phase))
    .contextMenu {
      if phase != .idle { Button("Stop Reading") { reader.stop() } }
    }
    .accessibilityLabel(phase == .playing ? "Pause" : phase == .idle ? "Read Aloud" : "Resume")
  }

  private func help(_ phase: ReadAloud.Phase) -> String {
    switch phase {
    case .idle: String(localized: "Read Aloud")
    case .loading: String(localized: "Getting the voice… (click to cancel)")
    #if os(macOS)
    case .playing: (reader.usingSystemVoice ? String(localized: "Reading with the Mac's voice. ") : "") + String(localized: "Pause (⌥-click to stop)")
    #else
    case .playing: (reader.usingSystemVoice ? String(localized: "Reading with the iPhone's voice. ") : "") + String(localized: "Pause")
    #endif
    case .paused: String(localized: "Resume (⌥-click to stop)")
    }
  }
}
