import AVFoundation
import SwiftUI
import SuslikKit

// feature: chat.voice
/// Voice messages from the composer: hold the microphone button to talk (let go to send, drag away to cancel) or click
/// it to start and click again to stop (on the iPhone: tap, or hold and let go). Recorded as 48 kHz mono PCM, then made into Ogg/Opus, the voice-note format the
/// gateway and the Telegram mirror take as a voice (and the Android app records).
@MainActor @Observable
public final class VoiceRecorder: NSObject {
  public static let shared = VoiceRecorder()
  public enum State: Equatable { case idle, recording, finishing }
  public private(set) var state: State = .idle
  public private(set) var elapsed: TimeInterval = 0
  /// The latest input levels, 0...1, newest last (the live waveform).
  public private(set) var levels: [Float] = []
  public private(set) var error: String?

  @ObservationIgnored private var recorder: AVAudioRecorder?
  @ObservationIgnored private var timer: Timer?
  @ObservationIgnored private var pcm: URL?
  /// Whether this recording set the iPhone's audio up (and gives it back when it ends).
  @ObservationIgnored private var tookSession = false

  /// Starts recording (asks for the microphone the first time).
  public func start() async {
    guard state == .idle else { return }
    error = nil
    switch AVCaptureDevice.authorizationStatus(for: .audio) {
    case .notDetermined:
      guard await AVCaptureDevice.requestAccess(for: .audio) else { error = "Suslik may not use the microphone"; return }
    case .denied, .restricted:
      #if os(macOS)
      error = "Allow Suslik to use the microphone in System Settings ▸ Privacy & Security ▸ Microphone"
      #else
      error = "Allow Suslik to use the microphone in Settings ▸ Privacy & Security ▸ Microphone"
      #endif
      return
    default: break
    }
    // The iPhone's audio is set up to record (not while Live listens in the room: it records through that).
    let ownSession = Platform.startRecording()
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-voice-\(UUID().uuidString).caf")
    let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 1,
                                   AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false]
    do {
      let r = try AVAudioRecorder(url: url, settings: settings)
      r.isMeteringEnabled = true
      guard r.record() else { if ownSession { Platform.stopRecording() }; error = "The microphone did not start"; return }
      recorder = r; pcm = url; tookSession = ownSession
      state = .recording; elapsed = 0; levels = []
      timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
        MainActor.assumeIsolated { VoiceRecorder.shared.tick() }
      }
    } catch {
      if ownSession { Platform.stopRecording() }
      self.error = PlainReason.of(error)
    }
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
  public func finish() async -> URL? {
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
      self.error = String(localized: "Could not make the voice message: \(PlainReason.of(error))")
      return nil
    }
  }

  public func cancel() {
    recorder?.stop()
    if let r = recorder { r.deleteRecording() }
    cleanup()
    state = .idle
  }

  private func cleanup() {
    timer?.invalidate(); timer = nil
    recorder = nil
    if tookSession { Platform.stopRecording(); tookSession = false }
  }
}

/// The composer's microphone: click to start and again to send, or hold and let go to send. Esc or × cancels.
public struct MicButton: View {
  let disabled: Bool
  let send: (URL) -> Void
  private var rec: VoiceRecorder { .shared }
  @State private var pressedAt: Date?
  @State private var holding = false

  public init(disabled: Bool, send: @escaping (URL) -> Void) { self.disabled = disabled; self.send = send }

  public var body: some View {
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
public struct RecordingBar: View {
  let send: (URL) -> Void
  private var rec: VoiceRecorder { .shared }

  public init(send: @escaping (URL) -> Void) { self.send = send }

  public var body: some View {
    HStack(spacing: 10) {
      Button { rec.cancel() } label: { Image(systemName: "xmark.circle.fill").font(.title3) }
        .buttonStyle(.borderless).foregroundStyle(.secondary)
        .keyboardShortcut(.cancelAction)
        .help("Cancel the recording")
        .accessibilityLabel("Cancel the recording")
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
/// waveform to jump there. Ogg/Opus (what voice notes are) is decoded on the device first; AVFoundation plays the rest.
public struct VoiceAttachmentView: View {
  let attachment: Attachment
  let backend: Backend
  var onAccent = false
  @State private var player = VoicePlayer()

  public init(attachment: Attachment, backend: Backend, onAccent: Bool = false) {
    self.attachment = attachment; self.backend = backend; self.onAccent = onAccent
  }

  public var body: some View {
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
      .accessibilityLabel(player.playing ? "Pause" : "Play")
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

  /// The file to play for [url], an Ogg voice note, decoded first when it is not yet: beside it ([decodedBeside]), else
  /// in this run's folder ([decodedApart]). Only a test gives [earlier], [folder] or [decode].
  static func playable(_ url: URL, earlier: URL? = nil, folder: DecodedFolder? = nil,
                       decode: @escaping @Sendable (URL, URL) throws -> Void = { _ = try OggOpus.decode(from: $0, to: $1) }) async throws -> URL {
    if let beside = decodedBeside(url, earlier: earlier) {
      // The note itself is played as it is. It is never decoded to, also when it is gone.
      if same(beside, url) { return url }
      if !FileManager.default.fileExists(atPath: beside.path) { try await Task.detached { try decode(url, beside) }.value }
      return beside
    }
    let key = try decodedKey(url)
    let own = folder ?? DecodedFolder.run
    let root = try own.url()
    let caf = try decodedApart(key, in: root)
    if !FileManager.default.fileExists(atPath: caf.path) {
      try await Task.detached { try VoicePlayer.decodeApart(url, to: caf, decode: decode) }.value
    }
    guard own.isStill(root) else { throw CocoaError(.fileReadNoSuchFile) }
    return caf
  }

  /// Where [url]'s decoded file is, for tests: the places [playable] takes, with [apart] for this run's folder.
  nonisolated static func decodedFile(for url: URL, earlier: URL? = nil, apart: URL? = nil) throws -> URL {
    if let file = decodedBeside(url, earlier: earlier) { return file }
    let key = try decodedKey(url)
    guard let apart else { throw CocoaError(.fileWriteNoPermission) }
    return try decodedApart(key, in: apart)
  }

  /// Where the URL's own extension calls put it ([earlier]): a .decoded.caf file right beside the note, or the note
  /// itself; nil when they give neither. (NSString's take another part of some names for the extension.)
  nonisolated static func decodedBeside(_ url: URL, earlier: URL? = nil) -> URL? {
    let before = earlier ?? url.deletingPathExtension().appendingPathExtension("decoded.caf")
    if same(before, url) { return url }
    // By bytes: as characters, some letters take the dot after them.
    let ending = Array(".decoded.caf".utf8)
    guard let path = bytes(before), path.suffix(ending.count).elementsEqual(ending),
          let file = try? SafeFilePath.file(named: before.lastPathComponent, in: url.deletingLastPathComponent()),
          same(file, before) else { return nil }
    return file
  }

  /// What another note's decoded file is named by: the note's path, size and time of change. Throws when the size and
  /// time can't be read.
  nonisolated static func decodedKey(_ url: URL) throws -> String {
    var info = stat()
    let found = url.withUnsafeFileSystemRepresentation { (p: UnsafePointer<CChar>?) -> Bool in
      guard let p else { return false }
      return stat(p, &info) == 0
    }
    guard found, let path = bytes(url) else { throw CocoaError(.fileReadUnknown) }
    // Four parts with "/" between them, which none of them holds. An id with a "/" is always replaced by its hash.
    let hex = path.map { String(format: "%02x", $0) }.joined()
    return "/\(hex)/\(info.st_size)/\(info.st_mtimespec.tv_sec)/\(info.st_mtimespec.tv_nsec)"
  }

  /// The file for [key] ([decodedKey]) in [folder]: its name is the key's hash. Nothing is made here.
  nonisolated static func decodedApart(_ key: String, in folder: URL) throws -> URL {
    let name = try SafeFilePath.folder(id: key, in: folder).lastPathComponent + ".caf"
    let file = try SafeFilePath.file(named: name, in: folder)
    // Not SafeFilePath's own stand-in for the name.
    guard file.lastPathComponent == name else { throw CocoaError(.fileWriteInvalidFileName) }
    return file
  }

  /// Decodes [note] under a new name in [file]'s folder, then moves it to [file]. The folder is not made here. How a
  /// move meets another one at the same time is the disk's, and nothing is synced.
  nonisolated static func decodeApart(_ note: URL, to file: URL, decode: (URL, URL) throws -> Void) throws {
    let fm = FileManager.default, folder = file.deletingLastPathComponent()
    let part = folder.appendingPathComponent("part-\(UUID().uuidString).caf")
    // Only this call's own part, and only when it was not moved.
    defer { try? fm.removeItem(at: part) }
    try decode(note, part)
    do { try fm.moveItem(at: part, to: file) } catch {
      // Another decode of the same note may have been first.
      guard fm.fileExists(atPath: file.path) else { throw error }
    }
  }

  /// The bytes the system gets for [url] (equal strings can be different bytes).
  nonisolated private static func bytes(_ url: URL) -> [UInt8]? {
    url.withUnsafeFileSystemRepresentation { (p: UnsafePointer<CChar>?) -> [UInt8]? in
      guard let p else { return nil }
      return Array(UnsafeRawBufferPointer(start: p, count: strlen(p)))
    }
  }

  /// Whether [a] and [b] are the same bytes in both forms SafeFilePath checks: as the URL, and as its path.
  nonisolated private static func same(_ a: URL, _ b: URL) -> Bool {
    guard let url = bytes(a), let path = bytes(URL(fileURLWithPath: a.path)) else { return false }
    return url == bytes(b) && path == bytes(URL(fileURLWithPath: b.path))
  }

  private func prepare(_ a: Attachment, backend: Backend) async {
    guard player == nil, !loading else { return }
    loading = true
    defer { loading = false }
    do {
      var url = try await FileCache.shared.url(for: a, backend: backend)
      if a.mimeType == "audio/ogg" || url.pathExtension.lowercased() == "ogg" || url.pathExtension.lowercased() == "opus" {
        url = try await Self.playable(url)
      }
      let p = try AVAudioPlayer(contentsOf: url)
      p.delegate = self
      p.prepareToPlay()
      player = p
      duration = p.duration
      let u = url
      levels = await Task.detached { OggOpus.waveform(of: u, bars: 36) }.value
    } catch {
      #if os(macOS)
      NSSound.beep()
      #endif
    }
  }

  private func play() {
    guard let p = player else { return }
    if let other = VoicePlayer.current, other !== self { other.pause() }
    VoicePlayer.current = self
    // The iPhone plays it with the silent switch on, as a voice message should.
    Platform.startPlayback()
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

/// This run's folder for decoded notes that can't be beside theirs: a new one in [parent] (Caches/Suslik), with a
/// random name, made when it is first needed and for this user only. A folder that was there is never used; one that
/// is gone or is another by now is left, and a new one is made. Earlier runs' folders are left to the system. Only a
/// test gives [parent] or [name].
@MainActor final class DecodedFolder {
  static let run = DecodedFolder()
  private let parent: URL?
  private let name: () -> String
  private var made: (url: URL, id: [UInt64])?

  init(parent: URL? = nil, name: @escaping () -> String = { "decoded-voice-\(UUID().uuidString)" }) {
    self.parent = parent
    self.name = name
  }

  func url() throws -> URL {
    if let made, isStill(made.url) { return made.url }
    made = nil
    let caches = parent ?? ComposerFiles.standard.downloads.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: caches, withIntermediateDirectories: true)
    for _ in 0..<5 {
      let random = name()
      let folder = try SafeFilePath.folder(id: random, in: caches)
      guard folder.lastPathComponent == random else { continue }
      // One step, which fails for anything that is there, a link too.
      let failed = folder.withUnsafeFileSystemRepresentation { (p: UnsafePointer<CChar>?) -> Int32 in
        guard let p else { return EINVAL }
        return mkdir(p, 0o700) == 0 ? 0 : errno
      }
      if failed == 0, let id = Self.id(folder) {
        made = (folder, id)
        return folder
      }
      guard failed == 0 || failed == EEXIST else { throw CocoaError(.fileWriteUnknown) }
    }
    throw CocoaError(.fileWriteFileExists)
  }

  /// Whether [url] is the folder this run made, and not another in its place.
  func isStill(_ url: URL) -> Bool {
    guard let made, made.url == url, let id = Self.id(url) else { return false }
    return id == made.id
  }

  /// The folder's disk and number on it; nil when it is no folder (or a link to one).
  private static func id(_ url: URL) -> [UInt64]? {
    var info = stat()
    let found = url.withUnsafeFileSystemRepresentation { (p: UnsafePointer<CChar>?) -> Bool in
      guard let p else { return false }
      return lstat(p, &info) == 0
    }
    guard found, info.st_mode & S_IFMT == S_IFDIR else { return nil }
    return [UInt64(bitPattern: Int64(info.st_dev)), UInt64(info.st_ino)]
  }
}
