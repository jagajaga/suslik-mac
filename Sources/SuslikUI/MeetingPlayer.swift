import AVFoundation
import SwiftUI
import SuslikKit

// feature: meetings.transcript
/// A recording's audio, streamed with the device token (AVPlayer over the meetings proxy): play, pause, seek, skip,
/// speed. One player per meeting page on the Mac and the iPhone; a voice's sample (a speaker's longest line, or a
/// voice's clip from Meeting Sync) plays through it too, so two sounds never play at once.
@MainActor @Observable
public final class AudioPlayer {
  public private(set) var player: AVPlayer?
  public private(set) var time: Double = 0
  public private(set) var duration: Double = 0
  public private(set) var playing = false
  public private(set) var failed = false
  public var rate: Float = 1
  /// Where a short sample stops by itself (a speaker's voice in the People tab).
  private var stopAt: Double?
  @ObservationIgnored private var observer: Any?
  @ObservationIgnored private var ended: Any?

  /// The voice clip loaded instead of a recording (Voices to Name's Hear), by its key (the voice).
  public private(set) var clip: String?

  public init() {}

  /// A voice's sample, a local file (VoiceClip): loaded and played from the start.
  public func playClip(_ file: URL, key: String) {
    load(AudioSource(url: file), fallbackDuration: nil)
    clip = key
    play()
  }

  public func load(_ source: AudioSource?, fallbackDuration: Double?) {
    stop()
    duration = fallbackDuration ?? 0
    guard let source else { failed = true; return }
    let asset = AVURLAsset(url: source.url, options: source.headers.isEmpty ? nil : ["AVURLAssetHTTPHeaderFieldsKey": source.headers])
    let item = AVPlayerItem(asset: asset)
    let p = AVPlayer(playerItem: item)
    player = p
    failed = false
    observer = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] t in
      MainActor.assumeIsolated { self?.tick(t.seconds) }
    }
    // The end of the recording: the button says Play again (the rate observer alone left it on Pause on the iPhone).
    ended = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
      MainActor.assumeIsolated { self?.playing = false }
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

  public func stop() {
    if let observer { player?.removeTimeObserver(observer) }
    if let ended { NotificationCenter.default.removeObserver(ended) }
    observer = nil
    ended = nil
    player?.pause()
    player = nil
    playing = false
    time = 0
    clip = nil
  }

  public func toggle() { playing ? pause() : play() }

  public func play() {
    guard let player else {
      #if os(macOS)
      NSSound.beep()
      #endif
      return
    }
    #if os(iOS)
    // Out loud with the ringer off, as any player (the default category is silenced by the switch).
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
    try? AVAudioSession.sharedInstance().setActive(true)
    #endif
    if duration > 0, time >= duration - 0.5 { seek(0) }
    player.playImmediately(atRate: rate)
    playing = true
  }

  public func pause() { player?.pause(); playing = false }

  public func seek(_ t: Double) {
    let to = max(0, duration > 0 ? min(t, duration) : t)
    time = to
    player?.seek(to: CMTime(seconds: to, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
  }

  /// Back or forward by `seconds` (the player's ±15 s).
  public func skip(_ seconds: Double) { seek(time + seconds) }

  /// From a transcript line: there, and playing.
  public func play(from t: Double, until end: Double? = nil) {
    seek(t)
    stopAt = end
    play()
  }

  /// The voice's longest line in `d`, at most 12 seconds: how a speaker sounds, from the recording itself.
  /// Whether there was a line to play.
  @discardableResult
  public func sample(_ d: MeetingDetail, speaker: Int) -> Bool {
    guard player != nil, let t = d.turns.filter({ $0.speaker == speaker }).max(by: { $0.end - $0.start < $1.end - $1.start }) else {
      #if os(macOS)
      NSSound.beep()
      #endif
      return false
    }
    play(from: t.start, until: min(t.end, t.start + 12))
    return true
  }

  /// 1× → 1.5× → 2× → 1×.
  public func cycleRate() {
    rate = rate == 1 ? 1.5 : rate == 1.5 ? 2 : 1
    if playing { player?.rate = rate }
  }

  public var rateLabel: String { rate == 1 ? "1×" : rate == 1.5 ? "1.5×" : "2×" }
}

/// The player under a recording: play/pause, back and forward 15 seconds, the position and length, a seek slider, the
/// speed. The Mac's is one line under the page; the iPhone's two (the slider over the buttons, which have room to be
/// thumb-sized), the same controls.
public struct PlayerBar: View {
  @Bindable var player: AudioPlayer
  @State private var scrubbing: Double?

  public init(player: AudioPlayer) { self.player = player }

  public var body: some View {
    #if os(macOS)
    HStack(spacing: 12) {
      playButton.font(.title3).frame(width: 28, height: 28)
      back
      time
      slider.controlSize(.small)
      length
      forward
      speed
      if player.failed { Image(systemName: "exclamationmark.triangle").foregroundStyle(.secondary).help("The audio can't be played") }
    }
    .padding(.horizontal, 16).padding(.vertical, 8)
    #else
    VStack(spacing: 4) {
      HStack(spacing: 10) {
        time
        slider
        length
      }
      HStack(spacing: 0) {
        speed.frame(width: 64, alignment: .leading)
        Spacer(minLength: 0)
        HStack(spacing: 28) {
          back.font(.title2)
          playButton.font(.system(size: 34)).frame(width: 44, height: 44)
          forward.font(.title2)
        }
        Spacer(minLength: 0)
        Group {
          if player.failed {
            Label("Can't play", systemImage: "exclamationmark.triangle").labelStyle(.iconOnly).foregroundStyle(.secondary)
              .accessibilityLabel("The audio can't be played")
          } else {
            Color.clear
          }
        }
        .frame(width: 64, height: 1, alignment: .trailing)
      }
    }
    .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 6)
    #endif
  }

  private var playButton: some View {
    Button { player.toggle() } label: {
      Image(systemName: player.playing ? "pause.fill" : "play.fill").contentTransition(.symbolEffect(.replace))
    }
    .buttonStyle(.borderless)
    .help(player.playing ? "Pause" : "Play")
    .accessibilityLabel(player.playing ? "Pause" : "Play")
    .accessibilityIdentifier("player.play")
    .disabled(player.failed)
  }

  private var back: some View {
    Button { player.skip(-15) } label: { Image(systemName: "gobackward.15") }
      .buttonStyle(.borderless).help("Back 15 seconds").accessibilityLabel("Back 15 seconds")
      .disabled(player.failed)
  }

  private var forward: some View {
    Button { player.skip(15) } label: { Image(systemName: "goforward.15") }
      .buttonStyle(.borderless).help("Forward 15 seconds").accessibilityLabel("Forward 15 seconds")
      .disabled(player.failed)
  }

  private var time: some View {
    Text(MeetingDetail.clock(scrubbing ?? player.time)).monospacedDigit().font(.callout).foregroundStyle(.secondary)
      .frame(minWidth: 44, alignment: .trailing)
  }

  private var length: some View {
    Text(MeetingDetail.clock(player.duration)).monospacedDigit().font(.callout).foregroundStyle(.secondary).frame(minWidth: 44, alignment: .leading)
  }

  private var slider: some View {
    Slider(value: Binding(get: { scrubbing ?? player.time }, set: { scrubbing = $0 }), in: 0...max(1, player.duration)) { editing in
      if !editing, let s = scrubbing { player.seek(s); scrubbing = nil }
    }
    .disabled(player.failed)
    .accessibilityLabel("Position")
  }

  private var speed: some View {
    Button(player.rateLabel) { player.cycleRate() }
      .buttonStyle(.bordered).controlSize(.small).monospacedDigit().frame(minWidth: 48)
      .help("Playback speed")
      .accessibilityLabel("Playback speed \(player.rateLabel)")
      .accessibilityIdentifier("player.speed")
  }
}
