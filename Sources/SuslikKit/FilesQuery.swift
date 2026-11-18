import Foundation

// feature: files.sort_search
/// Files as Finder and Google Drive find things (owner, 2026-11-18: "in files make sort, search etc"): every file is
/// loaded once, then sorted, filtered, searched and grouped here, on this Mac, so each change answers at once. The
/// server's search (`GET /api/v1/find?types=file`) adds what only it can match: typos, the other keyboard layout,
/// Cyrillic⇄Latin spelling, and the text inside the files.

/// What a file is, as the filter and the Kind column name it. The rule is the gateway's (`type` on /api/v1/files);
/// it is worked out here too for a gateway that does not send it yet.
public enum FileType: String, CaseIterable, Sendable, Identifiable, Codable {
  case image, pdf, document, audio, video, archive, other
  /// A meeting's transcript (Meeting Sync's, not a chat's file): listed only when asked for.
  case transcript

  public var id: String { rawValue }
  /// The kinds a chat's files come in, in the filter's order.
  public static let kinds: [FileType] = [.image, .pdf, .document, .audio, .video, .archive, .other]

  /// The filter's name for them.
  public var title: String {
    switch self {
    case .image: String(localized: "Images")
    case .pdf: String(localized: "PDFs")
    case .document: String(localized: "Documents")
    case .audio: String(localized: "Audio")
    case .video: String(localized: "Video")
    case .archive: String(localized: "Archives")
    case .other: String(localized: "Other")
    case .transcript: String(localized: "Transcripts")
    }
  }

  /// One file's kind (the list's Kind column).
  public var singular: String {
    switch self {
    case .image: String(localized: "Image")
    case .pdf: "PDF"
    case .document: String(localized: "Document")
    case .audio: String(localized: "Audio")
    case .video: String(localized: "Video")
    case .archive: String(localized: "Archive")
    case .other: String(localized: "File")
    case .transcript: String(localized: "Transcript")
    }
  }

  public var symbol: String {
    switch self {
    case .image: "photo"
    case .pdf: "doc.richtext"
    case .document: "doc.text"
    case .audio: "waveform"
    case .video: "film"
    case .archive: "archivebox"
    case .other: "doc"
    case .transcript: "text.quote"
    }
  }

  static let imageExt: Set<String> = ["jpg", "jpeg", "png", "gif", "webp", "heic", "heif", "bmp", "tif", "tiff", "svg"]
  static let videoExt: Set<String> = ["mp4", "mov", "m4v", "webm", "mkv", "avi"]
  static let audioExt: Set<String> = ["mp3", "m4a", "ogg", "oga", "opus", "wav", "flac", "aac"]
  static let archiveExt: Set<String> = ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz", "zst"]
  static let archiveMime: Set<String> = ["application/zip", "application/x-zip-compressed", "application/x-7z-compressed", "application/x-tar",
                                         "application/gzip", "application/x-gzip", "application/x-bzip2", "application/x-xz", "application/vnd.rar"]
  static let documentExt: Set<String> = ["txt", "md", "markdown", "csv", "tsv", "json", "xml", "html", "htm", "yaml", "yml", "log", "doc", "docx",
                                         "xls", "xlsx", "ppt", "pptx", "odt", "ods", "odp", "rtf", "pages", "numbers", "key", "epub"]

  /// The gateway's rule, checked in this order: image, video, audio, pdf, archive, document, other.
  public static func of(mime rawMime: String, kind: String, name: String) -> FileType {
    if kind == "transcript" { return .transcript }
    let mime = rawMime.lowercased()
    let ext = (name as NSString).pathExtension.lowercased()
    if mime.hasPrefix("image/") || kind == "photo" || imageExt.contains(ext) { return .image }
    if mime.hasPrefix("video/") || kind == "video" || videoExt.contains(ext) { return .video }
    if mime.hasPrefix("audio/") || kind == "audio" || kind == "voice" || audioExt.contains(ext) { return .audio }
    if mime == "application/pdf" || ext == "pdf" { return .pdf }
    if archiveMime.contains(mime) || mime.hasPrefix("application/x-rar") || archiveExt.contains(ext) { return .archive }
    if mime.hasPrefix("text/") || mime.contains("msword") || mime.contains("officedocument") || mime.contains("opendocument")
      || mime.contains("rtf") || mime.contains("epub") || documentExt.contains(ext) { return .document }
    return .other
  }
}

public extension FileItem {
  /// The server's `type` when it sent one, else the same rule worked out here.
  var fileType: FileType {
    if kind == "transcript" { return .transcript }
    if let t = type.flatMap(FileType.init(rawValue:)), t != .transcript { return t }
    return FileType.of(mime: mimeType, kind: kind, name: name)
  }
}

/// Who sent a file.
public enum FileFrom: String, CaseIterable, Sendable, Identifiable, Codable {
  case owner, bot
  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .owner: String(localized: "From Me")
    case .bot: String(localized: "From Суслик")
    }
  }
}

/// When a file was sent: a calendar period up to now, or a range of days (both days included).
public enum FileDateRange: Hashable, Sendable, Codable {
  case today, thisWeek, thisMonth
  case custom(from: Date, to: Date)

  public static let presets: [FileDateRange] = [.today, .thisWeek, .thisMonth]

  public func interval(now: Date, calendar: Calendar = .current) -> DateInterval {
    let unit: Calendar.Component
    switch self {
    case .today: unit = .day
    case .thisWeek: unit = .weekOfYear
    case .thisMonth: unit = .month
    case .custom(let from, let to):
      let a = calendar.startOfDay(for: min(from, to))
      let b = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: max(from, to))) ?? max(from, to)
      return DateInterval(start: a, end: b)
    }
    return calendar.dateInterval(of: unit, for: now) ?? DateInterval(start: calendar.startOfDay(for: now), duration: 86_400)
  }

  public func contains(_ date: TimeInterval, now: Date, calendar: Calendar = .current) -> Bool {
    let i = interval(now: now, calendar: calendar)
    let d = Date(timeIntervalSince1970: date)
    return d >= i.start && d < i.end
  }

  public func title(calendar: Calendar = .current) -> String {
    switch self {
    case .today: return String(localized: "Today")
    case .thisWeek: return String(localized: "This Week")
    case .thisMonth: return String(localized: "This Month")
    case .custom(let from, let to):
      let a = min(from, to), b = max(from, to)
      if calendar.isDate(a, inSameDayAs: b) { return a.formatted(.dateTime.day().month(.abbreviated).year()) }
      return "\(a.formatted(.dateTime.day().month(.abbreviated).year())) – \(b.formatted(.dateTime.day().month(.abbreviated).year()))"
    }
  }
}

/// What the list is narrowed to besides the search: kinds (any of them), one chat, a period, who sent it.
public struct FileFilters: Hashable, Sendable {
  public var types: Set<FileType> = []
  public var chatId: Int64?
  public var range: FileDateRange?
  public var from: FileFrom?

  public init(types: Set<FileType> = [], chatId: Int64? = nil, range: FileDateRange? = nil, from: FileFrom? = nil) {
    self.types = types; self.chatId = chatId; self.range = range; self.from = from
  }

  public var isEmpty: Bool { types.isEmpty && chatId == nil && range == nil && from == nil }

  public func admits(_ f: FileItem, now: Date, calendar: Calendar = .current) -> Bool {
    if !types.isEmpty, !types.contains(f.fileType) { return false }
    if types.isEmpty, f.fileType == .transcript { return false }
    if let chatId, f.chatId != chatId, f.fileType != .transcript { return false }
    if let range, !range.contains(f.date, now: now, calendar: calendar) { return false }
    if let from, f.from != from.rawValue { return false }
    return true
  }

  /// The filters as removable chips, in a stable order: kinds (the filter's order), chat, period, sender.
  public func chips(chatTitle: (Int64) -> String?, calendar: Calendar = .current) -> [FileChip] {
    var out: [FileChip] = []
    for t in FileType.allCases where types.contains(t) { out.append(FileChip(part: .type(t), label: t.title, symbol: t.symbol)) }
    if let chatId { out.append(FileChip(part: .chat, label: chatTitle(chatId) ?? String(localized: "Chat"), symbol: "bubble.left")) }
    if let range { out.append(FileChip(part: .range, label: range.title(calendar: calendar), symbol: "calendar")) }
    if let from { out.append(FileChip(part: .from, label: from.title, symbol: from == .owner ? "person" : "sparkles")) }
    return out
  }

  public mutating func remove(_ chip: FileChip) {
    switch chip.part {
    case .type(let t): types.remove(t)
    case .chat: chatId = nil
    case .range: range = nil
    case .from: from = nil
    }
  }
}

public struct FileChip: Hashable, Sendable, Identifiable {
  public enum Part: Hashable, Sendable { case type(FileType), chat, range, from }
  public var part: Part
  public var label: String
  public var symbol: String
  public var id: String {
    switch part {
    case .type(let t): "type:\(t.rawValue)"
    case .chat: "chat"
    case .range: "range"
    case .from: "from"
    }
  }
}

/// The order of the list: a column and a direction (Finder's "Sort By" and its order).
public struct FileSort: Hashable, Sendable {
  public enum Field: String, CaseIterable, Sendable, Identifiable {
    case date, name, size, kind, chat
    public var id: String { rawValue }
    public var title: String {
      switch self {
      case .date: String(localized: "Date Added")
      case .name: String(localized: "Name")
      case .size: String(localized: "Size")
      case .kind: String(localized: "Kind")
      case .chat: String(localized: "Chat")
      }
    }
    /// The direction a field starts in: newest and largest first, names A to Z.
    public var ascendingByDefault: Bool { self == .name || self == .kind || self == .chat }
  }

  public var field: Field
  public var ascending: Bool

  public init(_ field: Field, ascending: Bool? = nil) { self.field = field; self.ascending = ascending ?? field.ascendingByDefault }

  public static let newest = FileSort(.date, ascending: false)

  /// The two directions' names for this field ("Newest First" / "Oldest First").
  public var orderTitles: (ascending: String, descending: String) {
    switch field {
    case .date: (String(localized: "Oldest First"), String(localized: "Newest First"))
    case .size: (String(localized: "Smallest First"), String(localized: "Largest First"))
    default: (String(localized: "A to Z"), String(localized: "Z to A"))
    }
  }

  /// "date-desc": what UserDefaults keeps.
  public var stored: String { "\(field.rawValue)-\(ascending ? "asc" : "desc")" }
  public init(stored: String) {
    let p = stored.split(separator: "-").map(String.init)
    let f = p.first.flatMap(Field.init(rawValue:)) ?? .date
    self.init(f, ascending: p.count > 1 ? p[1] == "asc" : nil)
  }

  /// Whether [a] comes before [b]. Ties fall back to newest first, then name, so the order never jumps.
  public func before(_ a: FileItem, _ b: FileItem) -> Bool {
    func cmp(_ x: String, _ y: String) -> ComparisonResult { x.localizedStandardCompare(y) }
    let r: ComparisonResult
    switch field {
    case .date: r = a.date == b.date ? .orderedSame : (a.date < b.date ? .orderedAscending : .orderedDescending)
    case .name: r = cmp(a.name, b.name)
    case .size: r = a.size == b.size ? .orderedSame : (a.size < b.size ? .orderedAscending : .orderedDescending)
    case .kind: r = cmp(a.fileType.singular, b.fileType.singular)
    case .chat: r = cmp(a.chatTitle, b.chatTitle)
    }
    if r != .orderedSame { return ascending ? r == .orderedAscending : r == .orderedDescending }
    if a.date != b.date { return a.date > b.date }
    let n = cmp(a.name, b.name)
    if n != .orderedSame { return n == .orderedAscending }
    return a.id < b.id
  }
}

/// Grid or list (Finder's View menu).
public enum FilesLayout: String, CaseIterable, Sendable, Identifiable {
  case grid, list
  public var id: String { rawValue }
}

/// What the server's search found in a file: where in its name, and the bit of its text that matched.
public struct FileHit: Hashable, Sendable {
  public var titleHighlights: [Range<Int>]
  public var snippet: String
  public var highlights: [Range<Int>]
  public var why: [String]
  public init(titleHighlights: [Range<Int>] = [], snippet: String = "", highlights: [Range<Int>] = [], why: [String] = []) {
    self.titleHighlights = titleHighlights; self.snippet = snippet; self.highlights = highlights; self.why = why
  }

  /// The file items of a search's answer, by file id (the first hit of a file wins).
  public static func byFile(_ results: FindResults) -> [String: FileHit] {
    var out: [String: FileHit] = [:]
    for g in results.groups where g.type == "file" {
      for i in g.items {
        guard let id = i.fileId, out[id] == nil else { continue }
        out[id] = FileHit(titleHighlights: i.titleHighlights, snippet: i.snippet, highlights: i.highlights, why: i.why)
      }
    }
    return out
  }
}

/// A file as the list shows it: where the search matched its name (UTF-16 offsets) and, when its text matched, that
/// text with the match.
public struct FileRow: Hashable, Sendable, Identifiable {
  public var item: FileItem
  public var nameHighlights: [Range<Int>] = []
  public var snippet: String = ""
  public var highlights: [Range<Int>] = []
  public var id: String { item.id }
  public init(item: FileItem, nameHighlights: [Range<Int>] = [], snippet: String = "", highlights: [Range<Int>] = []) {
    self.item = item; self.nameHighlights = nameHighlights; self.snippet = snippet; self.highlights = highlights
  }

  /// Sort keys for the list's columns.
  public var name: String { item.name }
  public var chat: String { item.chatTitle }
  public var size: Int64 { item.size }
  public var date: TimeInterval { item.date }
  public var kind: String { item.fileType.singular }
}

/// The search, the filters and the order, applied to the loaded files.
public enum FilesQuery {
  /// The words of the query (an "exact phrase" in quotes is one).
  public static func terms(_ query: String) -> [String] {
    LocalChatFind.tokens(query).map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")) }.filter { !$0.isEmpty }
  }

  /// Every word is in the name or in the chat's title (any case, accents, ё as е).
  public static func matches(_ f: FileItem, terms: [String]) -> Bool {
    let name = f.name as NSString, chat = f.chatTitle as NSString
    return terms.allSatisfy { !LocalChatFind.ranges(of: $0, in: name).isEmpty || !LocalChatFind.ranges(of: $0, in: chat).isEmpty }
  }

  /// [items] narrowed by [filters] and [query] (here, and by the server's [hits] when it has answered), in [sort]'s order.
  public static func rows(_ items: [FileItem], query: String, hits: [String: FileHit]?, filters: FileFilters, sort: FileSort,
                          now: Date = Date(), calendar: Calendar = .current) -> [FileRow] {
    let words = terms(query)
    var out: [FileRow] = []
    for f in items where filters.admits(f, now: now, calendar: calendar) {
      guard !words.isEmpty else { out.append(FileRow(item: f)); continue }
      let local = matches(f, terms: words)
      let hit = hits?[f.fileId]
      guard local || hit != nil else { continue }
      var row = FileRow(item: f)
      let name = f.name as NSString
      let spans = LocalChatFind.merged(words.flatMap { LocalChatFind.ranges(of: $0, in: name) })
      row.nameHighlights = spans.isEmpty ? (hit?.titleHighlights ?? []) : spans
      // The text matched (not only the name): show where.
      if let hit, !hit.highlights.isEmpty, !hit.snippet.isEmpty { row.snippet = hit.snippet; row.highlights = hit.highlights }
      out.append(row)
    }
    return out.sorted { sort.before($0.item, $1.item) }
  }
}

/// Rows under date headers when the list is in date order (Today, Yesterday, This Week, then each month), else one
/// group without a title.
public struct FileGroup: Hashable, Sendable, Identifiable {
  public var id: String
  public var title: String
  public var rows: [FileRow]
}

public enum FileGroups {
  /// The bucket a date falls in: "today", "yesterday", "week", "2026-10" (a month), "undated".
  public static func bucket(_ date: TimeInterval, now: Date, calendar: Calendar = .current) -> String {
    guard date > 0 else { return "undated" }
    let d = Date(timeIntervalSince1970: date)
    if d >= now || calendar.isDate(d, inSameDayAs: now) { return "today" }
    if let y = calendar.date(byAdding: .day, value: -1, to: now), calendar.isDate(d, inSameDayAs: y) { return "yesterday" }
    if calendar.isDate(d, equalTo: now, toGranularity: .weekOfYear) { return "week" }
    let c = calendar.dateComponents([.year, .month], from: d)
    return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
  }

  public static func title(_ bucket: String, calendar: Calendar = .current, locale: Locale = .current) -> String {
    switch bucket {
    case "today": return String(localized: "Today")
    case "yesterday": return String(localized: "Yesterday")
    case "week": return String(localized: "This Week")
    case "undated": return String(localized: "Undated")
    default:
      let p = bucket.split(separator: "-").compactMap { Int($0) }
      guard p.count == 2, let d = calendar.date(from: DateComponents(year: p[0], month: p[1], day: 1)) else { return bucket }
      let f = DateFormatter()
      f.calendar = calendar; f.locale = locale; f.timeZone = calendar.timeZone
      // The month as a name standing alone ("November 2026", "Ноябрь 2026"), not "of November".
      f.dateFormat = "LLLL yyyy"
      let s = f.string(from: d)
      return s.prefix(1).uppercased() + s.dropFirst()
    }
  }

  public static func group(_ rows: [FileRow], sort: FileSort, now: Date = Date(), calendar: Calendar = .current) -> [FileGroup] {
    guard sort.field == .date else { return rows.isEmpty ? [] : [FileGroup(id: "all", title: "", rows: rows)] }
    var out: [FileGroup] = []
    for r in rows {
      let b = bucket(r.item.date, now: now, calendar: calendar)
      if let last = out.indices.last, out[last].id == b { out[last].rows.append(r) }
      else { out.append(FileGroup(id: b, title: title(b, calendar: calendar), rows: [r])) }
    }
    return out
  }
}
