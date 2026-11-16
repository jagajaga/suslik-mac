import Foundation

/// A note in the owner's Obsidian vault as the gateway lists it (src/notes.js): read-only, owner only.
public struct NoteRow: Hashable, Sendable, Identifiable {
  public var path: String
  public var title: String
  public var dir: String
  /// Unix seconds.
  public var mtime: Double
  public var personId: String?
  public var meetingId: String?
  public var date: String?
  /// Search results: the matched text, with «» around the hits.
  public var snippet: String?
  public var id: String { path }

  public init(path: String, title: String? = nil, dir: String? = nil, mtime: Double = 0, personId: String? = nil, meetingId: String? = nil,
              date: String? = nil, snippet: String? = nil) {
    self.path = path
    self.title = title ?? NoteRow.fileTitle(path)
    self.dir = dir ?? NoteRow.folder(of: path)
    self.mtime = mtime; self.personId = personId; self.meetingId = meetingId; self.date = date; self.snippet = snippet
  }

  init(_ j: J) {
    let path = j["path"].string
    self.init(path: path, title: j["title"].str, dir: j["dir"].exists ? j["dir"].string : nil, mtime: j["mtime"].double ?? 0,
              personId: j["personId"].str, meetingId: j["meetingId"].str, date: j["date"].str, snippet: j["snippet"].str)
  }

  static func fileTitle(_ path: String) -> String {
    let name = path.split(separator: "/").last.map(String.init) ?? path
    return name.hasSuffix(".md") ? String(name.dropLast(3)) : name
  }

  static func folder(of path: String) -> String {
    guard let i = path.lastIndex(of: "/") else { return "" }
    return String(path[..<i])
  }

  /// "Daily / 2026-10-29" for a daily note, the folder otherwise.
  public var place: String { dir.isEmpty ? "Notes" : dir.replacingOccurrences(of: "/", with: " / ") }
}

public struct NoteFolder: Hashable, Sendable, Identifiable {
  public var name: String
  public var path: String
  public var count: Int
  public var id: String { path }
  public init(name: String, path: String, count: Int) { self.name = name; self.path = path; self.count = count }
}

/// One folder's contents (GET /api/v1/notes?dir=).
public struct NoteListing: Hashable, Sendable {
  public var dir: String
  public var folders: [NoteFolder]
  public var notes: [NoteRow]
  public init(dir: String, folders: [NoteFolder], notes: [NoteRow]) { self.dir = dir; self.folders = folders; self.notes = notes }

  static func parse(_ j: J) -> NoteListing {
    NoteListing(dir: j["dir"].string,
                folders: j["folders"].array.map { NoteFolder(name: $0["name"].string, path: $0["path"].string, count: $0["count"].int ?? 0) },
                notes: j["notes"].array.map(NoteRow.init))
  }
}

// feature: notes
/// What the note page opens: a note by the path a link gives (GET /api/v1/notes/note?path=, which also answers with a
/// workspace document when the bot pointed a note link at one), or a document in the assistant's workspace
/// (GET /api/v1/notes/workspace?path=).
public enum NoteTarget: Hashable, Sendable {
  case vault(String)
  case workspace(String)

  public var path: String {
    switch self { case .vault(let p), .workspace(let p): p }
  }

  /// The `.suslikShow` target that opens it: "note:<path>", "workspace:<path>".
  public var showTarget: String {
    switch self {
    case .vault(let p): "note:\(p)"
    case .workspace(let p): "workspace:\(p)"
    }
  }

  /// The file's own name, for the page while it loads or when it is gone ("supplier-intros-2030-05-14.md").
  public var fileName: String {
    let name = path.split(separator: "/", omittingEmptySubsequences: true).last.map(String.init) ?? path
    return name.isEmpty ? path : name
  }
}

/// A whole note (GET /api/v1/notes/note?path=): its Markdown without frontmatter, where its [[links]] lead, what links
/// here. Also a document of the assistant's workspace (`source` .workspace): the same fields, with the file's name,
/// kind and size; a `.file` one has no Markdown and is opened as a file (GET /api/v1/notes/workspace/file?path=).
public struct Note: Hashable, Sendable {
  public enum Source: String, Hashable, Sendable { case vault, workspace }
  public enum Kind: String, Hashable, Sendable { case markdown, text, file }

  public var path: String
  public var title: String
  public var mtime: Double
  public var markdown: String
  /// Wiki-link target → the note's path, or nil when no note has that name.
  public var links: [String: String?]
  public var backlinks: [NoteRow]
  public var personId: String?
  public var meetingId: String?
  public var date: String?
  /// Where it is: the vault (Obsidian) or the assistant's workspace. A note from an older server is in the vault.
  public var source: Source
  public var kind: Kind
  /// The file's name ("supplier-intros-2030-05-14.md").
  public var name: String
  /// Bytes; nil when the server does not say.
  public var size: Int?
  public var contentType: String?

  public init(path: String, title: String, mtime: Double, markdown: String, links: [String: String?] = [:], backlinks: [NoteRow] = [],
              personId: String? = nil, meetingId: String? = nil, date: String? = nil, source: Source = .vault, kind: Kind = .markdown,
              name: String? = nil, size: Int? = nil, contentType: String? = nil) {
    self.path = path; self.title = title; self.mtime = mtime; self.markdown = markdown; self.links = links; self.backlinks = backlinks
    self.personId = personId; self.meetingId = meetingId; self.date = date
    self.source = source; self.kind = kind; self.name = name ?? NoteTarget.vault(path).fileName; self.size = size; self.contentType = contentType
  }

  public var isWorkspace: Bool { source == .workspace }

  public static func parse(_ data: Data) throws -> Note {
    let j = try J.parse(data)
    let path = j["path"].string
    var links: [String: String?] = [:]
    for (k, v) in j["links"].object { links[k] = .some(v.str) }
    let source = Source(rawValue: j["source"].str ?? "") ?? .vault
    let name = j["name"].str.flatMap { $0.isEmpty ? nil : $0 }
    return Note(path: path, title: j["title"].str ?? name.map(NoteRow.fileTitle) ?? NoteRow.fileTitle(path), mtime: j["mtime"].double ?? 0,
                markdown: j["markdown"].string, links: links, backlinks: j["backlinks"].array.map(NoteRow.init), personId: j["personId"].str,
                meetingId: j["meetingId"].str, date: j["date"].str, source: source, kind: Kind(rawValue: j["kind"].str ?? "") ?? .markdown,
                name: name, size: j["size"].int, contentType: j["contentType"].str)
  }

  /// Where it opens again: a workspace document by its path in the workspace (the server's, not the link's).
  public var target: NoteTarget { isWorkspace ? .workspace(path) : .vault(path) }

  public var folder: String { NoteRow.folder(of: path) }

  /// The Markdown the page draws: [[wiki-links]] as links to the notes they name, embeds as 📎 names, comments and
  /// callout markers gone, task boxes as ☐/☑, and the first heading left out when it only repeats the title.
  public var rendered: String { NoteMarkdown.prepare(markdown, links: links, title: title) }
}

// feature: notes
/// Why a note or a workspace document did not open, for the page to say so usefully.
public enum NoteFailure: Equatable, Sendable {
  /// 404 `file_gone`: the file is no longer in the assistant's workspace ([name] is the file's name).
  case fileGone(name: String)
  /// The server has no workspace documents (an older or other server): 404 "workspace is not set up on this server",
  /// or no such route at all.
  case workspaceUnavailable
  /// Anything else: the page says what the server said, as for any note.
  case other

  public static func of(_ error: Error, target: NoteTarget) -> NoteFailure {
    guard let g = error as? GatewayError, g.status == 404 else { return .other }
    let code = g.body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["code"] as? String
    if code == "file_gone" { return .fileGone(name: target.fileName) }
    if g.message.lowercased().contains("workspace is not set up") { return .workspaceUnavailable }
    // A 404 with no code from the workspace route is a server without it; a vault note's 404 is "no such note".
    if case .workspace = target, code == nil { return .workspaceUnavailable }
    return .other
  }
}

public enum NoteMarkdown {
  static let wiki = try! NSRegularExpression(pattern: "(!?)\\[\\[([^\\]|#\\n]+)(#[^\\]|\\n]*)?(?:\\|([^\\]\\n]*))?]]")

  /// A wiki-link's label: the alias when given, else the target's last path part.
  public static func label(target: String, alias: String?) -> String {
    if let a = alias?.trimmingCharacters(in: .whitespaces), !a.isEmpty { return a }
    return target.split(separator: "/").last.map(String.init) ?? target
  }

  public static func prepare(_ markdown: String, links: [String: String?], title: String? = nil) -> String {
    var s = markdown.replacingOccurrences(of: "\r\n", with: "\n")
    // HTML comments, including ones over several lines.
    while let open = s.range(of: "<!--") {
      guard let close = s.range(of: "-->", range: open.upperBound..<s.endIndex) else { s.removeSubrange(open.lowerBound...); break }
      s.removeSubrange(open.lowerBound..<close.upperBound)
    }
    var lines: [String] = []
    var fenced = false
    var droppedTitle = title == nil
    for var line in s.components(separatedBy: "\n") {
      let t = line.trimmingCharacters(in: .whitespaces)
      if t.hasPrefix("```") { fenced.toggle(); lines.append(line); continue }
      if fenced { lines.append(line); continue }
      if !droppedTitle, !t.isEmpty {
        droppedTitle = true
        if t.hasPrefix("# "), t.dropFirst(2).trimmingCharacters(in: .whitespaces).caseInsensitiveCompare(title ?? "") == .orderedSame { continue }
      }
      if t.hasPrefix(">") {
        // "> [!note] Heads up" → "> Heads up"; an empty quote line is left out.
        var q = t.dropFirst().trimmingCharacters(in: .whitespaces)
        if q.hasPrefix("[!"), let close = q.firstIndex(of: "]") {
          q = String(q[q.index(after: close)...]).trimmingCharacters(in: CharacterSet(charactersIn: "+- "))
        }
        if q.isEmpty { continue }
        line = "> " + q
      }
      for (box, mark) in [("[ ] ", "☐ "), ("[x] ", "☑ "), ("[X] ", "☑ ")] {
        for bullet in ["- ", "* ", "+ "] where t.hasPrefix(bullet + box) {
          line = bullet + mark + t.dropFirst(bullet.count + box.count)
        }
      }
      // Headings may close with #s ("## Title ##").
      if t.hasPrefix("#"), t.hasSuffix("#"), t.contains(" ") {
        line = t.replacingOccurrences(of: "\\s+#+$", with: "", options: .regularExpression)
      }
      lines.append(wikiLinks(line, links: links))
    }
    return lines.joined(separator: "\n")
  }

  /// [[Note]] → [Note](suslik://note/<path>) when the note exists, plain "Note" when not; ![[file]] → *📎 file*.
  public static func wikiLinks(_ line: String, links: [String: String?]) -> String {
    let ns = line as NSString
    let matches = wiki.matches(in: line, range: NSRange(location: 0, length: ns.length))
    guard !matches.isEmpty else { return line }
    var out = ""
    var last = 0
    for m in matches {
      out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
      let embed = ns.substring(with: m.range(at: 1)) == "!"
      let target = ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
      let alias = m.range(at: 4).location == NSNotFound ? nil : ns.substring(with: m.range(at: 4))
      let label = escape(label(target: target, alias: alias))
      if embed {
        out += "*📎 \(escape(target))*"
      } else if let path = links[target] ?? nil {
        out += "[\(label)](\(SuslikLink.noteURL(path)))"
      } else {
        out += label
      }
      last = m.range.location + m.range.length
    }
    return out + ns.substring(from: last)
  }

  /// Markdown's own markers in a label, escaped (a name with * or _ stays a name).
  static func escape(_ s: String) -> String {
    var out = ""
    for c in s { if "*_`[]".contains(c) { out.append("\\") }; out.append(c) }
    return out
  }

  /// How many entries a daily note has: top-level bullets and paragraphs ("Nov 16 · 5 entries").
  public static func entries(_ markdown: String) -> Int {
    var n = 0
    var inPara = false
    var fenced = false
    for line in markdown.components(separatedBy: "\n") {
      let t = line.trimmingCharacters(in: .whitespaces)
      if t.hasPrefix("```") { fenced.toggle(); continue }
      if fenced { continue }
      if t.isEmpty || t.hasPrefix("#") || t.hasPrefix("<!--") || t == "---" { inPara = false; continue }
      let indented = line.hasPrefix(" ") || line.hasPrefix("\t")
      if t.hasPrefix("- ") || t.hasPrefix("* ") || t.hasPrefix("+ ") || t.range(of: "^\\d+[.)] ", options: .regularExpression) != nil {
        if !indented { n += 1 }
        inPara = false
      } else if !inPara && !indented {
        n += 1; inPara = true
      }
    }
    return n
  }
}
