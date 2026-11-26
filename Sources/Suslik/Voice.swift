import AVFoundation
import SwiftUI
import SuslikKit
import SuslikUI

// feature: chat.voice
/// Voice messages from the composer: hold the microphone button to talk (let go to send, drag away to cancel) or click
/// it to start and click again to stop. Recorded as 48 kHz mono PCM, then made into Ogg/Opus, the voice-note format the
/// gateway and the Telegram mirror take as a voice (and the Android app records).
@MainActor @Observable
final class VoiceRecorder: NSObject {
  static let shared = VoiceRecorder()
  enum State: Equatable { case idle, recording, finishing }
  private(set) var state: State = .idle
  private(set) var elapsed: TimeInterval = 0
  /// The latest input levels, 0...1, newest last (the live waveform).
  private(set) var levels: [Float] = []
  private(set) var error: String?

  @ObservationIgnored private var recorder: AVAudioRecorder?
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var pcm: URL?

  /// Starts recording (asks for the microphone the first time).
  func start() async {
    guard state == .idle else { return }
    error = nil
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .notDetermined:
      guard await AVCaptureDevice.requestAccess(for: .audio) else { error = "Suslik may not use the microphone"; return }
    case .denied, .restricted:
      error = "Allow Suslik to use the microphone in System Settings ▸ Privacy & Security ▸ Microphone"
      return
    default: break
    }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-voice-\(UUID().uuidString).caf")
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
    do {
      let r = try AVAudioRecorder(url: url, settings: settings)
      r.isMeteringEnabled = true
      guard r.record() else { error = "The microphone did not start"; return }
      recorder = r; pcm = url
      state = .recording; elapsed = 0; levels = []
      timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
        MainActor.assumeIsolated { VoiceRecorder.shared.tick() }
      }
    } catch { self.error = error.localizedDescription }
  }

  private func tick() {
    guard let r = recorder else { return }
    r.updateMeters()
    elapsed = r.currentTime
    let db = r.averagePower(forChannel: 0)
    levels.append(max(0, min(1, (db + 50) / 50)))
    if levels.count > 60 { levels.removeFirst(levels.count - 60) }
    // Telegram's limit for a voice note is far away; an hour is plenty for a message.
    if elapsed > 3600 { Task { _ = await finish() } }
  }

  /// Stops and returns the Ogg/Opus file to send (nil for a slip under half a second, or a failure).
  func finish() async -> URL? {
    guard state == .recording, let r = recorder, let pcm else { return nil }
    let length = r.currentTime
    r.stop()
    cleanup()
    state = .finishing
    defer { state = .idle; try? FileManager.default.removeItem(at: pcm) }
    guard length >= 0.5 else { return nil }
    let ogg = FileManager.default.temporaryDirectory.appendingPathComponent("Suslik-voice", isDirectory: true)
    try? FileManager.default.createDirectory(at: ogg, withIntermediateDirectories: true)
    let f = DateFormatter()
    f.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
    let name = "Voice \(f.string(from: Date())).ogg"
    let out = ogg.appendingPathComponent(name)
    do {
      _ = try await Task.detached { try OggOpus.encode(from: pcm, to: out) }.value
      return out
    } catch {
      self.error = "Could not make the voice message: \(error.localizedDescription)"
      return nil
    }
  }

  func cancel() {
    recorder?.stop()
    if let r = recorder { r.deleteRecording() }
    cleanup()
    state = .idle
  }

  private func cleanup() {
    timer?.invalidate(); timer = nil
    recorder = nil
  }
}

/// The composer's microphone: click to start and again to send, or hold and let go to send. Esc or × cancels.
struct MicButton: View {
  let disabled: Bool
  let send: (URL) -> Void
  private var rec: VoiceRecorder { .shared }
  @State private var pressedAt: Date?
  @State private var holding = false

  var body: some View {
    Image(systemName: rec.state == .recording ? "stop.circle.fill" : "mic")
      .font(.title3)
      .foregroundStyle(rec.state == .recording ? Color.red : Color.secondary)
      .frame(width: 26, height: 30)
      .contentShape(Rectangle())
      .opacity(disabled ? 0.4 : 1)
      .help(rec.state == .recording ? "Stop and send the voice message" : "Record a voice message (click, or hold and let go)")
      .accessibilityAddTraits(.isButton)
      .accessibilityLabel(rec.state == .recording ? "Stop Recording" : "Record Voice Message")
      .gesture(
        DragGesture(minimumDistance: 0)
          .onChanged { _ in
            guard !disabled, pressedAt == nil else { return }
            pressedAt = Date()
            if rec.state == .idle { holding = true; Task { await rec.start() } }
          }
          .onEnded { _ in
            let held = pressedAt.map { Date().timeIntervalSince($0) } ?? 0
            pressedAt = nil
            if holding {
              holding = false
              // A click (short press) leaves it recording; a hold sends on release.
              if held > 0.4 { finish() }
            } else if rec.state == .recording {
              finish()
            }
          })
  }

  private func finish() {
    Task { if let url = await rec.finish() { send(url) } }
  }
}

/// While recording: a red dot, the time, the live level bars, Cancel and Send (replaces the text field).
struct RecordingBar: View {
  let send: (URL) -> Void
  private var rec: VoiceRecorder { .shared }

  var body: some View {
    HStack(spacing: 10) {
      Button { rec.cancel() } label: { Image(systemName: "xmark.circle.fill").font(.title3) }
        .buttonStyle(.borderless).foregroundStyle(.secondary)
        .keyboardShortcut(.cancelAction)
        .help("Cancel the recording")
      Circle().fill(Color.red).frame(width: 8, height: 8)
      Text(Duration.seconds(rec.elapsed).formatted(.time(pattern: .minuteSecond))).monospacedDigit()
      Waveform(levels: rec.levels, progress: 1, bars: 40).frame(height: 22)
      if rec.state == .finishing { ProgressView().controlSize(.small) }
    }
    .frame(maxWidth: .infinity)
  }
}

/// A recording's level bars, the played part in the accent colour.
struct Waveform: View {
  let levels: [Float]
  var progress: Double
  var bars = 40
  var tint: Color = .accentColor

  var body: some View {
    GeometryReader { g in
      let n = bars
      let step = g.size.width / CGFloat(n)
      let sampled = (0..<n).map { i -> Float in
        guard !levels.isEmpty else { return 0.1 }
        let j = levels.count >= n ? i * levels.count / n : levels.count - n + i
        return j >= 0 && j < levels.count ? levels[j] : 0.05
      }
      HStack(alignment: .center, spacing: max(1, step * 0.35)) {
        ForEach(0..<n, id: \.self) { i in
          Capsule()
            .fill(Double(i) / Double(n) < progress ? tint : Color.secondary.opacity(0.35))
            .frame(width: max(1.5, step * 0.65), height: max(3, g.size.height * CGFloat(max(0.08, sampled[i]))))
        }
      }
      .frame(width: g.size.width, height: g.size.height, alignment: .leading)
    }
  }
}

/// A voice or audio attachment in a message: play / pause, its waveform with the played part, the time; click on the
/// waveform to jump there. Ogg/Opus (what voice notes are) is decoded on this Mac first; AVFoundation plays the rest.
struct VoiceAttachmentView: View {
  let attachment: Attachment
  let backend: Backend
  var onAccent = false
  @State private var player = VoicePlayer()

  var body: some View {
    HStack(spacing: 10) {
      Button { Task { await player.toggle(attachment, backend: backend) } } label: {
        ZStack {
          Circle().fill(onAccent ? Color.white : Color.accentColor)
          if player.loading { ProgressView().controlSize(.small) }
          else {
            Image(systemName: player.playing ? "pause.fill" : "play.fill")
              .foregroundStyle(onAccent ? Color.accentColor : Color.white)
              .offset(x: player.playing ? 0 : 1)
          }
        }
        .frame(width: 32, height: 32)
      }
      .buttonStyle(.plain)
      .help(player.playing ? "Pause" : "Play")
      VStack(alignment: .leading, spacing: 3) {
        Waveform(levels: player.levels.isEmpty ? VoiceAttachmentView.placeholder(attachment.fileId) : player.levels,
                 progress: player.progress, bars: 36, tint: onAccent ? .white : .accentColor)
          .frame(height: 20)
          .contentShape(Rectangle())
          .onTapGesture { p in Task { await player.seek(fraction: p.x / 180, attachment, backend: backend) } }
        Text(timeText).font(.caption).monospacedDigit().foregroundStyle(onAccent ? Color.white.opacity(0.85) : .secondary)
      }
      .frame(width: 180)
    }
    .padding(.horizontal, 10).padding(.vertical, 7)
    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(onAccent ? Color.accentColor : Color.primary.opacity(0.06)))
    .onDisappear { player.stop() }
    .help(attachment.name)
  }

  private var timeText: String {
    let total = player.duration > 0 ? player.duration : Double(attachment.duration)
    let shown = player.playing || player.progress > 0 ? player.duration * player.progress : total
    return Duration.seconds(shown).formatted(.time(pattern: .minuteSecond))
  }

  /// Bars before the file is loaded: steady, from its id, so the same message always looks the same.
  static func placeholder(_ seed: String) -> [Float] {
    var h: UInt64 = 1469598103934665603
    for b in seed.utf8 { h = (h ^ UInt64(b)) &* 1099511628211 }
    return (0..<36).map { i in
      h = h &* 6364136223846793005 &+ 1442695040888963407
      return 0.25 + Float(h >> 40 & 0xFF) / 255 * 0.6 * (i % 5 == 0 ? 0.6 : 1)
    }
  }
}

@MainActor @Observable
final class VoicePlayer: NSObject, AVAudioPlayerDelegate {
  private(set) var playing = false
  private(set) var loading = false
  private(set) var progress: Double = 0
  private(set) var duration: Double = 0
  private(set) var levels: [Float] = []
  @ObservationIgnored private var player: AVAudioPlayer?
  @ObservationIgnored private var timer: Timer?
  /// The one playing anywhere (starting another pauses it).
  private static weak var current: VoicePlayer?

  func toggle(_ a: Attachment, backend: Backend) async {
    if playing { pause(); return }
    await prepare(a, backend: backend)
    play()
  }

  func seek(fraction: Double, _ a: Attachment, backend: Backend) async {
    await prepare(a, backend: backend)
    guard let p = player else { return }
    p.currentTime = max(0, min(1, fraction)) * p.duration
    progress = p.duration > 0 ? p.currentTime / p.duration : 0
    if !playing { play() }
  }

  private func prepare(_ a: Attachment, backend: Backend) async {
    guard player == nil, !loading else { return }
    loading = true
    defer { loading = false }
    do {
      var url = try await FileCache.shared.url(fileId: a.fileId, name: a.name, backend: backend)
      if a.mimeType == "audio/ogg" || url.pathExtension.lowercased() == "ogg" || url.pathExtension.lowercased() == "opus" {
        let caf = url.deletingPathExtension().appendingPathExtension("decoded.caf")
        if !FileManager.default.fileExists(atPath: caf.path) {
          let src = url
          _ = try await Task.detached { try OggOpus.decode(from: src, to: caf) }.value
        }
        url = caf
      }
      let p = try AVAudioPlayer(contentsOf: url)
      p.delegate = self
      p.prepareToPlay()
      player = p
      duration = p.duration
      let u = url
      levels = await Task.detached { OggOpus.waveform(of: u, bars: 36) }.value
    } catch { NSSound.beep() }
  }

  private func play() {
    guard let p = player else { return }
    if let other = VoicePlayer.current, other !== self { other.pause() }
    VoicePlayer.current = self
    p.play()
    playing = true
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
      MainActor.assumeIsolated {
        guard let self, let p = self.player, p.duration > 0 else { return }
        self.progress = p.currentTime / p.duration
      }
    }
  }

  func pause() {
    player?.pause(); playing = false
    timer?.invalidate(); timer = nil
  }

  func stop() {
    pause()
    player?.currentTime = 0
    progress = 0
  }

  nonisolated func audioPlayerDidFinishPlaying(_ p: AVAudioPlayer, successfully flag: Bool) {
    Task { @MainActor in self.stop() }
  }
}
