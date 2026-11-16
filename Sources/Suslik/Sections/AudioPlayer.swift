import AVFoundation
import SwiftUI
import SuslikKit

/// A recording's audio, streamed with the device token (AVPlayer over the meetings proxy): play, pause, seek, speed.
@MainActor @Observable
final class AudioPlayer {
  private(set) var player: AVPlayer?
  private(set) var time: Double = 0
  private(set) var duration: Double = 0
  private(set) var playing = false
  private(set) var failed = false
  var rate: Float = 1
  /// Where a short sample stops by itself (a speaker's voice in the People tab).
  private var stopAt: Double?
  @ObservationIgnored private var observer: Any?

  func load(_ source: AudioSource?, fallbackDuration: Double?) {
    stop()
    duration = fallbackDuration ?? 0
    guard let source else { failed = true; return }
    let asset = AVURLAsset(url: source.url, options: source.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": source.headers])
    let p = AVPlayer(playerItem: AVPlayerItem(asset: asset))
    player = p
    failed = false
    observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] t in
      MainActor.assumeIsolated { self?.tick(t.seconds) }
    }
    Task {
      if let d = try? await asset.load(.duration), d.seconds.isFinite, d.seconds > 0 { duration = d.seconds }
    }
  }

  private func tick(_ t: Double) {
    guard let player else { return }
    time = t
    playing = player.rate > 0
    if let s = stopAt, t >= s { pause(); stopAt = nil }
    if player.currentItem?.status == .failed { failed = true }
  }

  func stop() {
    if let observer { player?.removeTimeObserver(observer) }
    observer = nil
    player?.pause()
    player = nil
    playing = false
    time = 0
  }

  func toggle() { playing ? pause() : play() }

  func play() {
    guard let player else { NSSound.beep(); return }
    if duration > 0, time >= duration - 0.5 { seek(0) }
    player.playImmediately(atRate: rate)
    playing = true
  }

  func pause() { player?.pause(); playing = false }

  func seek(_ t: Double) {
    let to = max(0, duration > 0 ? min(t, duration) : t)
    time = to
    player?.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
  }

  /// From a transcript line: there, and playing.
  func play(from t: Double, until end: Double? = nil) {
    seek(t)
    stopAt = end
    play()
  }

  /// 1× → 1.5× → 2× → 1×.
  func cycleRate() {
    rate = rate == 1 ? 1.5 : rate == 1.5 ? 2 : 1
    if playing { player?.rate = rate }
  }

  var rateLabel: String { rate == 1 ? "1×" : rate == 1.5 ? "1.5×" : "2×" }
}

/// The player under a recording: play/pause, the position and length, a seek slider, the speed.
struct PlayerBar: View {
  @Bindable var player: AudioPlayer
  @State private var scrubbing: Double?

  var body: some View {
    HStack(spacing: 12) {
      Button { player.toggle() } label: {
        Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.title3).frame(width: 28, height: 28)
      }
      .buttonStyle(.borderless)
      .help(player.playing ? "Pause" : "Play")
      .disabled(player.failed)
      Button { player.seek(player.time - 15) } label: { Image(systemName: "gobackward.15") }.buttonStyle(.borderless).help("Back 15 seconds")
        .disabled(player.failed)
      Text(MeetingDetail.clock(scrubbing ?? player.time)).monospacedDigit().font(.callout).foregroundStyle(.secondary)
        .frame(minWidth: 44, alignment: .trailing)
      Slider(value: Binding(get: { scrubbing ?? player.time }, set: { scrubbing = $0 }), in: 0...max(1, player.duration)) { editing in
        if !editing, let s = scrubbing { player.seek(s); scrubbing = nil }
      }
      .controlSize(.small)
      .disabled(player.failed)
      Text(MeetingDetail.clock(player.duration)).monospacedDigit().font(.callout).foregroundStyle(.secondary).frame(minWidth: 44, alignment: .leading)
      Button(player.rateLabel) { player.cycleRate() }
        .buttonStyle(.bordered).controlSize(.small).monospacedDigit().frame(minWidth: 48)
        .help("Playback speed")
      if player.failed { Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).help("The audio can't be played") }
    }
    .padding(.horizontal, 16).padding(.vertical, 8)
  }
}
