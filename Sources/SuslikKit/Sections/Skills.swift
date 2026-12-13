import Foundation

/// The bot's "💾 Learned: updated `name`" notices (sus core SkillNotice.java): each skill named becomes a link to its
/// page at the change the notice announced.
public enum SkillNotice {
  static let prefix = "💾 Learned:"
  static let pattern = try! NSRegularExpression(pattern: "\\b(created|updated|archived|restored) `([a-z0-9][a-z0-9._-]{0,99})`")

  public static func validName(_ s: String) -> Bool {
    s.range(of: "^[a-z0-9][a-z0-9._-]{0,99}$", options: .regularExpression) != nil
  }

  /// "suslik://skill/<name>?at=<ms>" (no `at` for a message without a date).
  public static func link(_ name: String, dateSec: TimeInterval) -> String {
    let ms = Int64((dateSec * 1000).rounded())
    return "suslik://skill/\(name)" + (dateSec > 0 ? "?at=\(ms)" : "")
  }

  /// The skills a notice names, in its order (none for any other text).
  public static func names(_ text: String) -> [String] {
    guard text.hasPrefix(prefix) else { return [] }
    let ns = text as NSString
    return pattern.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 2)) }
  }

  /// The notice with every skill name as a Markdown link; any other text unchanged.
  public static func linkify(_ text: String, dateSec: TimeInterval) -> String {
    guard text.hasPrefix(prefix) else { return text }
    let ns = text as NSString
    let matches = pattern.matches(in: text, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return text }
    var out = ""
    var last = 0
    for m in matches {
      out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
      let verb = ns.substring(with: m.range(at: 1)), name = ns.substring(with: m.range(at: 2))
      out += "\(verb) [\(name)](\(link(name, dateSec: dateSec)))"
      last = m.range.location + m.range.length
    }
    return out + ns.substring(from: last)
  }
}

/// A learned skill as GET /api/v1/skills/:name?at= gives it (owner only): the whole skill, and the change asked about.
public struct SkillPage: Hashable, Sendable {
  public enum Line: Hashable, Sendable {
    case same(String), added(String), removed(String), skipped(Int)
  }
  public struct Change: Hashable, Sendable {
    /// Milliseconds.
    public var at: Double
    public var created: Bool
    public var archived: Bool
    public var added: Int
    public var removed: Int
    /// nil: an archive, or a change too big to diff.
    public var diff: [Line]?
  }
  /// A diff line as shown: heading marks and list markers tidied, the heading flag for bold.
  public struct Shown: Hashable, Sendable {
    public enum Kind: Hashable, Sendable { case same, added, removed, gap }
    public var kind: Kind
    public var text: String
    public var heading: Bool
  }

  public var name: String
  public var title: String
  public var description: String
  public var markdown: String
  public var archived: Bool
  /// Milliseconds.
  public var updatedAt: Double
  public var versions: Int
  public var change: Change?

  public init(name: String, title: String, description: String, markdown: String, archived: Bool = false, updatedAt: Double,
              versions: Int, change: Change?) {
    self.name = name; self.title = title; self.description = description; self.markdown = markdown; self.archived = archived
    self.updatedAt = updatedAt; self.versions = versions; self.change = change
  }

  public static func parse(_ data: Data) throws -> SkillPage {
    let j = try J.parse(data)
    var change: Change?
    let c = j["change"]
    if c.exists {
      var diff: [Line]?
      if c["diff"].exists {
        diff = c["diff"].array.compactMap { l in
          switch l["op"].string {
          case "+": .added(l["text"].string)
          case "-": .removed(l["text"].string)
          case " ": .same(l["text"].string)
          case "…": .skipped(l["skipped"].int ?? 0)
          default: nil
          }
        }
      }
      change = Change(at: c["at"].double ?? 0, created: c["created"].bool ?? false, archived: c["archived"].bool ?? false,
                      added: c["added"].int ?? 0, removed: c["removed"].int ?? 0, diff: diff)
    }
    let name = j["name"].string
    return SkillPage(name: name, title: j["title"].str ?? name, description: j["description"].string, markdown: j["markdown"].string,
                     archived: j["archived"].bool ?? false, updatedAt: j["updatedAt"].double ?? 0, versions: j["versions"].int ?? 1,
                     change: change)
  }

  /// The page's title: the skill's own first "# " heading, else its title.
  public var heading: String {
    for line in markdown.components(separatedBy: "\n") where line.hasPrefix("# ") {
      let t = line.dropFirst(2).trimmingCharacters(in: .whitespaces)
      if !t.isEmpty { return t }
    }
    return title
  }

  /// The skill without its first heading (the page shows it as the title).
  public var body: String {
    var lines = markdown.components(separatedBy: "\n")
    if let i = lines.firstIndex(where: { $0.hasPrefix("# ") }), lines[i].dropFirst(2).trimmingCharacters(in: .whitespaces) == heading {
      lines.remove(at: i)
    }
    return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
  }

  /// "New skill", "Archived" or "What changed".
  public var changeTitle: String {
    guard let change else { return "What changed" }
    return change.created ? "New skill" : change.archived ? "Archived" : "What changed"
  }

  /// The diff as shown: blank lines and rules left out, a gap never twice in a row nor last.
  public var shownDiff: [Shown] {
    guard let change, !change.created, let diff = change.diff else { return [] }
    var out: [Shown] = []
    for l in diff {
      let (kind, raw): (Shown.Kind, String)
      switch l {
      case .same(let t): (kind, raw) = (.same, t)
      case .added(let t): (kind, raw) = (.added, t)
      case .removed(let t): (kind, raw) = (.removed, t)
      case .skipped:
        if out.last?.kind != .gap { out.append(Shown(kind: .gap, text: "", heading: false)) }
        continue
      }
      let t = raw.trimmingCharacters(in: .whitespaces)
      if t.isEmpty || t == "---" || t == "***" { continue }
      var text = t
      var heading = false
      if text.hasPrefix("#") {
        let stripped = text.drop(while: { $0 == "#" })
        if stripped.first == " " { text = stripped.trimmingCharacters(in: .whitespaces); heading = true }
      }
      for p in ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "+ "] where text.hasPrefix(p) { text = "• " + text.dropFirst(p.count); break }
      out.append(Shown(kind: kind, text: text, heading: heading))
    }
    if out.last?.kind == .gap { out.removeLast() }
    return out
  }
}
