import Foundation

// feature: chat.sources
/// A source the bot read for a reply: one of its suslik:// links to a meeting, a mail (inbox), a note or a person
/// (Android SusSources), or a document in the assistant's workspace. Shown as chips under the reply and counted in its action row.
public struct SourceLink: Hashable, Sendable, Identifiable {
  public enum Kind: String, Sendable { case meeting, inbox, note, person, workspace }
  public var kind: Kind
  /// The meeting id, inbox item id, note path or person id.
  public var target: String
  public var title: String
  public var url: URL
  public var id: String { url.absoluteString }

  public init?(url: URL, title: String) {
    guard url.scheme == "suslik", let host = url.host, let kind = Kind(rawValue: host) else { return nil }
    // A note's path keeps its slashes ("suslik://note/People/Marcus Fairweather"), and whatever else the bot wrote
    // ("../../../home/…", "//home/…"): decoded once, from the link's text (feature: notes).
    var path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
    if path.hasPrefix("/") { path.removeFirst() }
    let decoded = kind == .note || kind == .workspace ? DeepLink.documentPath(path) : (path.removingPercentEncoding ?? path)
    guard let target = decoded, !target.isEmpty else { return nil }
    self.kind = kind
    self.target = target
    self.url = url
    let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
    self.title = t.isEmpty ? (target as NSString).lastPathComponent : t
  }

  /// What RootView's `.suslikShow` takes for the places another part of the app opens: "note:<path>", "inbox:<id>".
  public var showTarget: String? {
    switch kind {
    case .note: "note:\(target)"
    case .workspace: "workspace:\(target)"
    case .inbox: "inbox:\(target)"
    case .meeting, .person: nil
    }
  }
}

public extension Markdown {
  /// Every source link of a reply, each once, in reading order, titled by its link text.
  static func sources(_ text: String) -> [SourceLink] {
    var out: [SourceLink] = []
    var seen = Set<String>()
    let styled = inline(text)
    for run in styled.runs {
      guard let url = run.link, let s = SourceLink(url: url, title: String(styled[run.range].characters)) else { continue }
      if seen.insert(s.id).inserted { out.append(s) }
    }
    return out
  }

  /// What a listener should hear of a reply (the gateway's speechText, for the Mac's own voice when the server's is
  /// refused): the visible words; code blocks are not read, tables row by row, headings and items as sentences.
  static func speechText(_ text: String) -> String {
    let cyrillic = text.unicodeScalars.filter { (0x400...0x4FF).contains($0.value) }.count
    let latin = text.unicodeScalars.filter { $0.isASCII && CharacterSet.letters.contains($0) }.count
    let ru = cyrillic > 0 && Double(cyrillic) >= Double(latin) * 0.5
    let codeNote = ru ? "Блок кода пропущен." : "Code block skipped."
    func sentence(_ s: String) -> String {
      let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
      guard let last = t.last else { return t }
      return ".!?…:;,)»\"'”".contains(last) ? t : t + "."
    }
    func words(_ s: String) -> String {
      plain(s).replacingOccurrences(of: "https?://[^\\s)>\\]]+", with: "", options: .regularExpression)
        .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
    var out: [String] = []
    for b in blocks(text) {
      switch b {
      case .paragraph(let s), .quote(let s): let w = words(s); if !w.isEmpty { out.append(w) }
      case .heading(_, let s): out.append(sentence(words(s)))
      case .bullet(let items), .numbered(_, let items): out += items.map { sentence(words($0)) }
      case .code: if out.last != codeNote { out.append(codeNote) }
      case .table(let t): out += ([t.header] + t.rows).map { sentence($0.map(words).filter { !$0.isEmpty }.joined(separator: ", ")) }
      case .rule: break
      }
    }
    return out.filter { !$0.isEmpty && $0 != "." }.joined(separator: "\n\n")
  }
}

/// A finished bot turn's thinking steps, kept per reply so "Thought for 23 s ›" stays above it after the turn, after
/// scrolling and after a restart (Android ThinkingSteps, suslik-thinking-steps.json, the newest 300).
public struct FinishedRun: Codable, Hashable, Sendable {
  public var chatId: Int64
  public var messageId: Int64
  public var runId: String
  public var startedAt: Double
  public var thoughtMs: Double
  public var steps: [ActivityStep]

  public init(chatId: Int64, messageId: Int64, runId: String, startedAt: Double, thoughtMs: Double, steps: [ActivityStep]) {
    self.chatId = chatId; self.messageId = messageId; self.runId = runId; self.startedAt = startedAt; self.thoughtMs = thoughtMs
    self.steps = steps
  }

  /// A finished activity with its reply and steps; nil for one still going or without either.
  public init?(_ a: Activity, now: Double = Date().timeIntervalSince1970 * 1000) {
    guard !a.active, a.phase == "done", let mid = a.messageId, mid > 0, !a.steps.isEmpty else { return nil }
    self.init(chatId: a.chatId, messageId: mid, runId: a.runId, startedAt: a.startedAt,
              thoughtMs: a.thoughtMs ?? max(0, now - a.startedAt), steps: a.steps)
  }

  /// "Thought for 23 s".
  public var thoughtFor: String { String(localized: "Thought for \(FinishedRun.duration(ms: thoughtMs))") }

  /// "23 s", "1 min 5 s", "12 min" (Android ThinkingSteps.duration).
  public static func duration(ms: Double) -> String {
    let s = max(1, Int((ms / 1000).rounded()))
    if s < 60 { return String(localized: "\(s) s") }
    let m = s / 60, rest = s % 60
    return m >= 10 || rest == 0 ? String(localized: "\(m) min") : String(localized: "\(m) min \(rest) s")
  }

  /// "4 steps".
  public var stepsCount: String { steps.count == 1 ? "1 step" : "\(steps.count) steps" }
}

// feature: chat.thinking
/// Finished runs on disk (Application Support/Suslik/thinking-steps.json), the newest [keep].
public final class FinishedRuns: @unchecked Sendable {
  public static let keep = 300
  private let url: URL?
  private let lock = NSLock()
  private var runs: [FinishedRun] = []

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([FinishedRun].self, from: d) { runs = saved }
  }

  public func run(chatId: Int64, messageId: Int64) -> FinishedRun? {
    lock.withLock { runs.last { $0.chatId == chatId && $0.messageId == messageId } }
  }

  /// Keeps [r] (replacing an older copy for the same reply), dropping the oldest past [keep]. False when unchanged.
  @discardableResult public func add(_ r: FinishedRun) -> Bool {
    let changed: Bool = lock.withLock {
      if runs.last(where: { $0.chatId == r.chatId && $0.messageId == r.messageId }) == r { return false }
      runs.removeAll { $0.chatId == r.chatId && $0.messageId == r.messageId }
      runs.append(r)
      if runs.count > FinishedRuns.keep { runs.removeFirst(runs.count - FinishedRuns.keep) }
      return true
    }
    if changed { save() }
    return changed
  }

  public func forget(chatId: Int64) {
    lock.withLock { runs.removeAll { $0.chatId == chatId } }
    save()
  }

  public var count: Int { lock.withLock { runs.count } }

  private func save() {
    guard let url else { return }
    let snapshot = lock.withLock { runs }
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: url, options: .atomic) }
  }
}
