import Foundation

// feature: notes
/// A workspace document's file, downloaded through the gateway (GET /api/v1/notes/workspace/file) into the app's file
/// cache: Caches/Suslik/files/workspace-<hash of path, time and size>/<name>. A changed file is fetched again, the same
/// one is not. The Mac's document page (its preview, Show in Finder, Open in…) and the iPhone's Quick Look use it.
public enum WorkspaceFiles {
  /// Where [note]'s file is kept once downloaded.
  public static func cached(_ note: Note, files: ComposerFiles = .standard) throws -> URL {
    var h: UInt64 = 0xcbf29ce484222325
    for b in "\(note.path)|\(note.mtime)|\(note.size ?? -1)".utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
    return try files.downloaded(fileId: "workspace-" + String(h, radix: 16), name: note.name)
  }

  /// [note]'s file on this device, downloaded first when it is not kept yet.
  public static func url(_ note: Note, backend: SectionsBackend, files: ComposerFiles = .standard) async throws -> URL {
    let dest = try cached(note, files: files)
    if FileManager.default.fileExists(atPath: dest.path) { return dest }
    let data = try await backend.workspaceFile(path: note.path)
    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: dest, options: .atomic)
    return dest
  }

  /// What a workspace link opens on this device: the document (its kind, name, size) and its file, downloaded.
  public static func fetch(_ target: NoteTarget, backend: SectionsBackend, files: ComposerFiles = .standard) async throws -> (Note, URL) {
    let note = try await backend.note(target)
    return (note, try await url(note, backend: backend, files: files))
  }
}

// feature: notes
/// A CSV or TSV document as a table (the bot keeps logs and exports so: "supplier-calls.csv"). The first row is the
/// header; quoted fields may hold the separator, quotes ("") and line breaks; short rows are padded, long ones cut to the
/// header's width.
public enum DelimitedTable {
  /// At most this many rows are drawn; the page says how many there are.
  public static let maxRows = 500

  /// The separator a file of this name uses, or nil when it is not a table file.
  public static func separator(forName name: String) -> Character? {
    switch (name as NSString).pathExtension.lowercased() {
    case "csv": ","
    case "tsv", "tab": "\t"
    default: nil
    }
  }

  /// The rows of [text], every field as written (quotes removed).
  public static func rows(_ text: String, separator: Character) -> [[String]] {
    var rows: [[String]] = []
    var row: [String] = []
    var field = ""
    var quoted = false
    var atFieldStart = true
    var chars = text.hasPrefix("\u{FEFF}") ? Substring(text.dropFirst()) : Substring(text)
    while let c = chars.popFirst() {
      if quoted {
        if c == "\"" {
          if chars.first == "\"" { field.append("\""); chars.removeFirst() } else { quoted = false }
        } else { field.append(c) }
        continue
      }
      switch c {
      case "\"" where atFieldStart: quoted = true; atFieldStart = false
      case separator: row.append(field); field = ""; atFieldStart = true
      case "\n", "\r\n", "\r":
        row.append(field); field = ""; atFieldStart = true
        rows.append(row); row = []
      default: field.append(c); atFieldStart = false
      }
    }
    if !field.isEmpty || !row.isEmpty { row.append(field); rows.append(row) }
    return rows.filter { !($0.count == 1 && $0[0].trimmingCharacters(in: .whitespaces).isEmpty) }
  }

  /// [text] as a table with [rows] of at most [limit] rows, and how many rows it has in all; nil without a header.
  public static func parse(_ text: String, separator: Character, limit: Int = maxRows) -> (table: MarkdownTable, total: Int)? {
    let all = rows(text, separator: separator)
    guard let header = all.first, header.contains(where: { !$0.trimmingCharacters(in: .whitespaces).isEmpty }) else { return nil }
    let width = header.count
    func fit(_ r: [String]) -> [String] {
      let cells = r.map { $0.replacingOccurrences(of: "\r\n", with: " ").replacingOccurrences(of: "\n", with: " ") }
      return cells.count >= width ? Array(cells.prefix(width)) : cells + Array(repeating: "", count: width - cells.count)
    }
    let body = all.dropFirst()
    let table = MarkdownTable(header: fit(header), rows: body.prefix(limit).map(fit), alignments: Array(repeating: .none, count: width))
    return (table, body.count)
  }
}

public extension Note {
  /// A `.text` document's own text (the server sends it as one fenced code block).
  var plainText: String? {
    guard kind == .text else { return nil }
    var lines = markdown.components(separatedBy: "\n")
    guard let first = lines.first, first.hasPrefix("```") else { return markdown }
    let fence = String(first.prefix { $0 == "`" })
    lines.removeFirst()
    while let last = lines.last, last.isEmpty { lines.removeLast() }
    if let last = lines.last, last == fence { lines.removeLast() }
    return lines.joined(separator: "\n")
  }

  /// A CSV or TSV document of the assistant's workspace as a table (and how many rows it has in all).
  var table: (table: MarkdownTable, total: Int)? {
    guard isWorkspace, let sep = DelimitedTable.separator(forName: name), let text = plainText else { return nil }
    return DelimitedTable.parse(text, separator: sep)
  }
}

public extension WorkspaceFiles {
  /// A file on this device for what a suslik://workspace or suslik://note link points at, for a preview (the iPhone's
  /// Quick Look): a workspace document's own file, downloaded through the gateway and cached; a vault note's Markdown,
  /// written beside them under the note's name.
  static func localCopy(_ target: NoteTarget, backend: SectionsBackend, files: ComposerFiles = .standard) async throws -> URL {
    let note = try await backend.note(target)
    if note.isWorkspace { return try await url(note, backend: backend, files: files) }
    let dest = try cached(Note(path: "vault/" + note.path, title: note.title, mtime: note.mtime, markdown: "", name: note.name,
                           size: note.markdown.utf8.count), files: files)
    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data(note.markdown.utf8).write(to: dest, options: .atomic)
    return dest
  }
}
