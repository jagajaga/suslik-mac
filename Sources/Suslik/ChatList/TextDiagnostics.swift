import AppKit
import Foundation

/// The chat's text drawn or not: a self-check of the rows on screen, and a log of what happened before one was found
/// without its text (owner, 2026-11-16: a whole chat's text invisible, "still bug!!!", the trigger unknown).
///
/// Every finding is repaired at once (the row adopts its layout again) and written as one JSON line to
/// /Users/Shared/Suslik/diagnostics/text-draw.log (readable by any user on the Mac: the build account reads it), with
/// the last events before it: chat switches, the palette, Quick Ask, Suggestions review, appearance, sleep and wake,
/// windows hidden and shown, backing changes.
@MainActor
final class TextDiagnostics {
  static let shared = TextDiagnostics()

  /// Where the lines go (`SUSLIK_TEXT_DIAGNOSTICS` overrides it; the tests write to a temporary file).
  var url: URL
  /// The last events, newest last.
  private(set) var events: [(Date, String)] = []
  /// The lines written (the tests read them).
  private(set) var lines: [String] = []
  /// Times AppKit tried to clear an adopted container (MessageTextView refused it).
  private(set) var refusals = 0
  func refused() {
    refusals += 1
    note("refused: AppKit cleared an adopted text container")
  }
  /// Findings, written or not (one line a second at most).
  private(set) var findings = 0
  private var lastWrite: [String: Date] = [:]
  private var lists: [WeakList] = []
  private var checkWork: DispatchWorkItem?
  private var observers: [NSObjectProtocol] = []
  private var appearanceObservation: NSKeyValueObservation?
  private let queue = DispatchQueue(label: "suslik.text-diagnostics", qos: .utility)

  private struct WeakList { weak var list: ChatListController? }

  private init() {
    let path = ProcessInfo.processInfo.environment["SUSLIK_TEXT_DIAGNOSTICS"] ?? "/Users/Shared/Suslik/diagnostics/text-draw.log"
    url = URL(fileURLWithPath: path)
    observe()
  }

  // MARK: events

  /// Something that happened (kept for the next finding's line).
  func note(_ event: String) {
    events.append((Date(), event))
    if events.count > 30 { events.removeFirst(events.count - 30) }
  }

  /// An event after which the rows on screen are checked (a moment later, once AppKit has drawn).
  func noteAndCheck(_ event: String) {
    note(event)
    scheduleCheck(event)
  }

  func register(_ list: ChatListController) {
    lists.removeAll { $0.list == nil }
    lists.append(WeakList(list: list))
  }

  private func observe() {
    let ws = NSWorkspace.shared.notificationCenter
    let pairs: [(NotificationCenter, Notification.Name, String)] = [
      (ws, NSWorkspace.willSleepNotification, "system will sleep"),
      (ws, NSWorkspace.didWakeNotification, "system did wake"),
      (ws, NSWorkspace.screensDidSleepNotification, "screens did sleep"),
      (ws, NSWorkspace.screensDidWakeNotification, "screens did wake"),
      (ws, NSWorkspace.sessionDidBecomeActiveNotification, "session active"),
      (.default, NSApplication.didBecomeActiveNotification, "app active"),
      (.default, NSApplication.didResignActiveNotification, "app inactive"),
      (.default, NSApplication.didChangeScreenParametersNotification, "screen parameters changed"),
      (.default, NSWindow.didChangeOcclusionStateNotification, "window occlusion changed"),
      (.default, NSWindow.didChangeBackingPropertiesNotification, "window backing changed"),
      (.default, NSWindow.didChangeScreenNotification, "window screen changed"),
    ]
    for (center, name, label) in pairs {
      observers.append(center.addObserver(forName: name, object: nil, queue: .main) { n in
        var label = label
        if let w = n.object as? NSWindow {
          label += " (\(w.title.isEmpty ? String(describing: type(of: w)) : w.title), visible=\(w.occlusionState.contains(.visible)))"
        }
        MainActor.assumeIsolated { TextDiagnostics.shared.noteAndCheck(label) }
      })
    }
    appearanceObservation = NSApplication.shared.observe(\.effectiveAppearance, options: [.new]) { app, _ in
      let name = app.effectiveAppearance.name.rawValue
      DispatchQueue.main.async { MainActor.assumeIsolated { TextDiagnostics.shared.noteAndCheck("appearance \(name)") } }
    }
  }

  // MARK: checks

  private func scheduleCheck(_ reason: String) {
    checkWork?.cancel()
    let work = DispatchWorkItem {
      MainActor.assumeIsolated {
        let me = TextDiagnostics.shared
        me.checkWork = nil
        for l in me.lists { l.list?.checkVisibleText(reason: reason) }
      }
    }
    checkWork = work
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
  }

  /// A text view that had lost its adopted layout and took it back (MessageTextView.repair).
  func lost(_ v: MessageTextView, when: String) {
    var problem = [String: Int]()
    problem["containerLost"] = 1
    write(reason: "text view repaired in \(when)", window: v.window, chatId: nil, visible: nil, problems: problem, rows: [])
  }

  /// What the rows on screen draw: [found] counts by kind of problem (none: nothing is written).
  func report(reason: String, window: NSWindow?, chatId: String?, visible: Int, problems: [String: Int], rows: [[String: Any]]) {
    guard problems.values.contains(where: { $0 > 0 }) else { return }
    write(reason: reason, window: window, chatId: chatId, visible: visible, problems: problems, rows: rows)
  }

  private func write(reason: String, window: NSWindow?, chatId: String?, visible: Int?, problems: [String: Int], rows: [[String: Any]]) {
    findings += 1
    let now = Date()
    // A storm of findings (every frame) writes one line a second for each reason.
    guard now.timeIntervalSince(lastWrite[reason] ?? .distantPast) > 1 else { return }
    lastWrite[reason] = now
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    var line: [String: Any] = [
      "time": iso.string(from: now),
      "reason": reason,
      "problems": problems,
      "appActive": NSApp?.isActive ?? false,
      "appAppearance": NSApp?.effectiveAppearance.name.rawValue ?? "",
      "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
      "events": events.suffix(20).map { ["t": iso.string(from: $0.0), "e": $0.1] },
    ]
    if let chatId { line["chatId"] = chatId }
    if let visible { line["visibleRows"] = visible }
    if !rows.isEmpty { line["rows"] = Array(rows.prefix(12)) }
    if let window {
      line["windowVisible"] = window.occlusionState.contains(.visible)
      line["windowKey"] = window.isKeyWindow
      line["backingScale"] = window.backingScaleFactor
      line["windowAppearance"] = window.effectiveAppearance.name.rawValue
      line["windowSize"] = [window.frame.width, window.frame.height]
    }
    guard let data = try? JSONSerialization.data(withJSONObject: line, options: [.sortedKeys]),
          let text = String(data: data, encoding: .utf8) else { return }
    lines.append(text)
    if lines.count > 50 { lines.removeFirst() }
    let url = self.url
    queue.async { TextDiagnostics.append(text, to: url) }
  }

  nonisolated private static func append(_ line: String, to url: URL) {
    let fm = FileManager.default
    let dir = url.deletingLastPathComponent()
    if !fm.fileExists(atPath: dir.path) {
      try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
      // Any user on the Mac reads (and writes) it: the umask would leave it the owner's only.
      try? fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: dir.path)
      try? fm.setAttributes([.posixPermissions: 0o777], ofItemAtPath: dir.deletingLastPathComponent().path)
    }
    if !fm.fileExists(atPath: url.path) {
      fm.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o666])
      try? fm.setAttributes([.posixPermissions: 0o666], ofItemAtPath: url.path)
    }
    guard let h = try? FileHandle(forWritingTo: url) else { return }
    defer { try? h.close() }
    // Kept small: past 2 MB the log starts again.
    if let size = try? h.seekToEnd(), size > 2_000_000 { try? h.truncate(atOffset: 0) }
    try? h.write(contentsOf: Data((line + "\n").utf8))
  }
}
