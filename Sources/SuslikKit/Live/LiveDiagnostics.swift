import Foundation

// feature: live.session
/// What the live assistant did with the Mac's sound, kept in memory for the last call so the owner can send it to his
/// own server after a call that went wrong ("it heard only me"): the sound devices, every process Core Audio lists,
/// which of them were tapped and when, each tap's result codes, how many buffers each side delivered and how loud.
/// Never sound, never transcript text, never contact names: only what the capture code itself notes here.
public final class LiveDiagnostics: @unchecked Sendable {
  public static let shared = LiveDiagnostics()

  private let lock = NSLock()
  private var lines: [String] = []
  private var started = Date()
  private var lastProcesses: String?
  /// The report keeps the first lines (the start) and the most recent ones.
  public static let maxLines = 3000

  public init() {}

  /// A new call: the report starts over.
  public func begin(_ header: [String]) {
    lock.withLock {
      lines = []; started = Date(); lastProcesses = nil
      for h in header { lines.append(h) }
    }
    note("live started")
  }

  /// One timestamped line ("+12.3 s tap: Chrome ids [41] → ok").
  public func note(_ text: String) {
    let clean = text.replacingOccurrences(of: "\n", with: " ")
    lock.withLock {
      let t = Date().timeIntervalSince(started)
      lines.append(String(format: "+%7.1f s  ", t) + clean)
      if lines.count > Self.maxLines { lines.remove(at: Self.maxLines / 4) }
    }
  }

  /// The process list, noted in full when it changed since the last time it was read (else one short line).
  public func processes(_ ps: [CallApps.Process], why: String) {
    let text = Self.describe(ps)
    let same = lock.withLock { () -> Bool in
      defer { lastProcesses = text }
      return lastProcesses == text
    }
    note(same ? "processes (\(why)): unchanged, \(ps.count)" : "processes (\(why)), \(ps.count): \(text)")
  }

  /// "com.google.Chrome.helper pid 812 obj 41 PLAYING; ? pid 90 obj 12; …"
  public static func describe(_ ps: [CallApps.Process]) -> String {
    ps.sorted { $0.id < $1.id }
      .map { "\($0.bundleID.isEmpty ? "?" : $0.bundleID) pid \($0.pid) obj \($0.id)\($0.playing ? " PLAYING" : "")" }
      .joined(separator: "; ")
  }

  /// A device's name without its owner's ("Ann's AirPods Pro" → "…'s AirPods Pro").
  public static func deviceName(_ name: String) -> String {
    for mark in ["’s ", "'s "] {
      if let r = name.range(of: mark) { return "…" + name[r.lowerBound...] }
    }
    return name
  }

  /// The whole report as text.
  public func report() -> String {
    lock.withLock { lines.joined(separator: "\n") + "\n" }
  }

  public var isEmpty: Bool { lock.withLock { lines.isEmpty } }
}
