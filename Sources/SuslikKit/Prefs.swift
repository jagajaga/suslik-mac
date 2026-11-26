import Foundation
import Observation

/// This Mac's own settings (UserDefaults): notifications, read aloud, downloads. One shared, observable instance, so
/// the Settings window and the rest of the app see the same values.
@MainActor @Observable
public final class Prefs {
  public static let shared = Prefs()

  @ObservationIgnored private let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    notificationPreview = defaults.object(forKey: Keys.preview) as? Bool ?? true
    soundsInOpenChat = defaults.object(forKey: Keys.sounds) as? Bool ?? true
    readAloud = ReadAloudChoice(engine: TTSEngine(rawValue: defaults.string(forKey: Keys.engine) ?? "") ?? .elevenLabs,
                                voiceId: defaults.string(forKey: Keys.voice), voiceName: defaults.string(forKey: Keys.voiceName))
    autoDownload = AutoDownload(stored: defaults.string(forKey: Keys.autoDownload) ?? "")
  }

  enum Keys {
    static let preview = "notify.preview", sounds = "notify.soundsInOpenChat"
    static let engine = "tts.engine", voice = "tts.voice", voiceName = "tts.voiceName"
    static let autoDownload = "files.autoDownload"
  }

  /// The reply's text in notifications, or only "New reply" (privacy).
  public var notificationPreview: Bool { didSet { defaults.set(notificationPreview, forKey: Keys.preview) } }
  /// A soft sound when a reply finishes in the chat on screen.
  public var soundsInOpenChat: Bool { didSet { defaults.set(soundsInOpenChat, forKey: Keys.sounds) } }
  public var readAloud: ReadAloudChoice {
    didSet {
      defaults.set(readAloud.engine.rawValue, forKey: Keys.engine)
      defaults.set(readAloud.voiceId, forKey: Keys.voice)
      defaults.set(readAloud.voiceName, forKey: Keys.voiceName)
    }
  }
  public var autoDownload: AutoDownload { didSet { defaults.set(autoDownload.stored, forKey: Keys.autoDownload) } }
}

public enum TTSEngine: String, CaseIterable, Sendable {
  /// Natural voices through the server (owner only); the system voice reads when it fails.
  case elevenLabs
  /// The Mac's own voice (Spoken Content).
  case system
}

/// Who reads answers aloud: the engine and, for ElevenLabs, the voice (nil = the server's default).
public struct ReadAloudChoice: Hashable, Sendable {
  public var engine: TTSEngine
  public var voiceId: String?
  public var voiceName: String?
  public init(engine: TTSEngine, voiceId: String? = nil, voiceName: String? = nil) {
    self.engine = engine; self.voiceId = voiceId; self.voiceName = voiceName
  }

  /// The voice to ask the server for: the chosen one if the server still offers it, else its default.
  public func voice(in info: TTSInfo) -> String {
    if let voiceId, info.voices.contains(where: { $0.id == voiceId }) { return voiceId }
    return info.defaultVoice.isEmpty ? (info.voices.first?.id ?? "") : info.defaultVoice
  }
}

/// Which files are fetched as soon as their message is shown; the rest wait for a click.
public enum AutoDownload: Hashable, Sendable {
  case always
  case never
  /// Files up to this many megabytes.
  case upTo(Int)

  public static let limits = [1, 5, 10, 25, 50, 100]

  init(stored: String) {
    switch stored {
    case "never": self = .never
    case let s where s.hasPrefix("upTo:"): self = Int(s.dropFirst(5)).map { .upTo(max(1, $0)) } ?? .always
    default: self = .always
    }
  }

  var stored: String {
    switch self {
    case .always: "always"
    case .never: "never"
    case .upTo(let mb): "upTo:\(mb)"
    }
  }

  /// Whether a file of [size] bytes downloads by itself. An unknown size (0: the bot's own files often come without
  /// one) counts as small.
  public func allows(size: Int64) -> Bool {
    switch self {
    case .always: true
    case .never: false
    case .upTo(let mb): size <= Int64(mb) * 1_048_576
    }
  }
}

// feature: connect.list
/// The first run's optional "Connect your sources" on this Mac: offered once per server, and the sources he skipped
/// there (Skip only marks the row; Connect still works). Kept apart from Connections' files, which keep nothing.
@MainActor public struct SourcesStepMemory {
  let defaults: UserDefaults

  public init(defaults: UserDefaults = .standard) { self.defaults = defaults }

  /// One entry per server, however its address was typed.
  static func key(_ server: String, _ what: String) -> String { "sourcesStep.\(what)." + (ServerAddress.normalize(server) ?? server) }

  public func offered(_ server: String) -> Bool { defaults.bool(forKey: Self.key(server, "offered")) }
  public func markOffered(_ server: String) { defaults.set(true, forKey: Self.key(server, "offered")) }

  public func skipped(_ server: String) -> Set<String> { Set(defaults.stringArray(forKey: Self.key(server, "skipped")) ?? []) }
  public func skip(_ id: String, on server: String) {
    defaults.set(Array(skipped(server).union([id])).sorted(), forKey: Self.key(server, "skipped"))
  }
}
