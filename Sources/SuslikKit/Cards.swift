import Foundation

/// An interactive card on a bot reply (API.md "Interactive cards"): buttons, a single choice, a checklist, a short
/// form or a confirmation. Answered once; then frozen with the answer on every device.
public struct Card: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var kind: String = "buttons"
  public var title: String = ""
  public var text: String?
  public var media: CardGallery?
  public var options: [CardOption] = []
  public var items: [CardItem] = []
  public var fields: [CardField] = []
  public var submit: String?
  public var cancel: String?
  public var danger: Bool = false
  public var minSelect: Int?
  public var maxSelect: Int?
  /// The card's language when the bot gave one ("ru", "en"): the gateway words its answer line in it.
  public var lang: String?
  public var state: String = "open"
  public var answer: CardAnswer?

  public var isOpen: Bool { state != "answered" && answer == nil }
  /// The action button's label, with the API's defaults per kind.
  public var submitLabel: String {
    if let submit, !submit.isEmpty { return submit }
    switch kind {
    case "choice": return String(localized: "Choose")
    case "form": return String(localized: "Send")
    case "confirm": return "OK"
    default: return String(localized: "Submit")
    }
  }
  public var cancelLabel: String { (cancel?.isEmpty == false ? cancel : nil) ?? "Cancel" }

  public init(id: String, kind: String, title: String, text: String? = nil, options: [CardOption] = [], items: [CardItem] = [],
              fields: [CardField] = [], submit: String? = nil, cancel: String? = nil, danger: Bool = false) {
    self.id = id; self.kind = kind; self.title = title; self.text = text; self.options = options; self.items = items
    self.fields = fields; self.submit = submit; self.cancel = cancel; self.danger = danger
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    kind = (try? c.decode(String.self, forKey: .kind)) ?? "buttons"
    title = (try? c.decode(String.self, forKey: .title)) ?? ""
    text = try? c.decodeIfPresent(String.self, forKey: .text)
    media = try? c.decode(CardGallery.self, forKey: .media)
    options = (try? c.decode([CardOption].self, forKey: .options)) ?? []
    items = (try? c.decode([CardItem].self, forKey: .items)) ?? []
    fields = (try? c.decode([CardField].self, forKey: .fields)) ?? []
    submit = try? c.decodeIfPresent(String.self, forKey: .submit)
    cancel = try? c.decodeIfPresent(String.self, forKey: .cancel)
    danger = (try? c.decode(Bool.self, forKey: .danger)) ?? false
    minSelect = try? c.decodeIfPresent(Int.self, forKey: .minSelect)
    maxSelect = try? c.decodeIfPresent(Int.self, forKey: .maxSelect)
    lang = try? c.decodeIfPresent(String.self, forKey: .lang)
    state = (try? c.decode(String.self, forKey: .state)) ?? "open"
    answer = try? c.decodeIfPresent(CardAnswer.self, forKey: .answer)
  }

  /// Why this reply cannot be sent yet (shown under the card), or nil when it is fine. The server checks the same.
  public func problem(with r: CardReply) -> String? {
    switch (kind, r.action) {
    case (_, "cancel"), (_, "option"): return nil
    case ("choice", _): return r.option == nil ? String(localized: "Pick one") : nil
    case ("checklist", _):
      let n = r.selected.count
      if let lo = minSelect, n < lo { return String(localized: "Pick at least \(lo)") }
      if let hi = maxSelect, n > hi { return String(localized: "Pick at most \(hi)") }
      return nil
    case ("form", _):
      for f in fields where f.required && f.type != "toggle" {
        let v = r.values[f.id]
        if v == nil || v == .null || v?.string?.trimmingCharacters(in: .whitespaces).isEmpty == true { return String(localized: "\(f.label) is needed") }
      }
      return nil
    default: return nil
    }
  }

  /// Whether the card speaks Russian, as the gateway decides it (cards.js cardLang): its `lang`, else mostly Cyrillic
  /// letters in the bot's own words on it (title, text, action labels), the item and option labels only when those have
  /// none (they are often data: senders, subjects).
  public var isRussian: Bool {
    if let lang, !lang.isEmpty { return lang.lowercased().hasPrefix("ru") }
    func count(_ parts: [String?]) -> (cyr: Int, lat: Int) {
      var cyr = 0, lat = 0
      for p in parts.compactMap({ $0 }) {
        for u in p.unicodeScalars {
          if (0x0400...0x04FF).contains(u.value) { cyr += 1 } else if u.isASCII, u.properties.isAlphabetic { lat += 1 }
        }
      }
      return (cyr, lat)
    }
    var n = count([title, text, submit, cancel])
    if n.cyr == 0, n.lat == 0 { n = count(items.map(\.label) + options.map(\.label)) }
    return n.cyr > n.lat
  }

  /// The checklist's starting selection: the items the bot suggested.
  public var suggested: Set<String> { Set(items.filter(\.checked).map(\.id)) }
}

public struct CardOption: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var label: String = ""
  public var description: String?
  public var style: String = "default"
  public var url: String?
  public init(id: String, label: String, description: String? = nil, style: String = "default", url: String? = nil) {
    self.id = id; self.label = label; self.description = description; self.style = style; self.url = url
  }
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    label = (try? c.decode(String.self, forKey: .label)) ?? id
    description = try? c.decodeIfPresent(String.self, forKey: .description)
    style = (try? c.decode(String.self, forKey: .style)) ?? "default"
    url = try? c.decodeIfPresent(String.self, forKey: .url)
  }
}

public struct CardItem: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var label: String = ""
  public var detail: String?
  public var meta: String?
  public var checked: Bool = false
  public init(id: String, label: String, detail: String? = nil, meta: String? = nil, checked: Bool = false) {
    self.id = id; self.label = label; self.detail = detail; self.meta = meta; self.checked = checked
  }
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    label = (try? c.decode(String.self, forKey: .label)) ?? id
    detail = try? c.decodeIfPresent(String.self, forKey: .detail)
    meta = try? c.decodeIfPresent(String.self, forKey: .meta)
    checked = (try? c.decode(Bool.self, forKey: .checked)) ?? false
  }
}

public struct CardField: Codable, Hashable, Sendable, Identifiable {
  public var id: String
  public var type: String = "text"
  public var label: String = ""
  public var placeholder: String?
  public var value: JSONValue?
  public var min: Double?
  public var max: Double?
  public var step: Double?
  public var required: Bool = false
  public var multiline: Bool = false
  public init(id: String, type: String, label: String, placeholder: String? = nil, value: JSONValue? = nil, required: Bool = false) {
    self.id = id; self.type = type; self.label = label; self.placeholder = placeholder; self.value = value; self.required = required
  }
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    type = (try? c.decode(String.self, forKey: .type)) ?? "text"
    label = (try? c.decode(String.self, forKey: .label)) ?? id
    placeholder = try? c.decodeIfPresent(String.self, forKey: .placeholder)
    value = try? c.decodeIfPresent(JSONValue.self, forKey: .value)
    min = try? c.decodeIfPresent(Double.self, forKey: .min)
    max = try? c.decodeIfPresent(Double.self, forKey: .max)
    step = try? c.decodeIfPresent(Double.self, forKey: .step)
    required = (try? c.decode(Bool.self, forKey: .required)) ?? false
    multiline = (try? c.decode(Bool.self, forKey: .multiline)) ?? false
  }
}

public struct CardAnswer: Codable, Hashable, Sendable {
  public var action: String = "option"
  public var option: String?
  public var selected: [String]?
  public var values: [String: JSONValue]?
  public var summary: String = ""
  public var at: Double = 0
  public var via: String = "app"
  public init(action: String, option: String? = nil, selected: [String]? = nil, values: [String: JSONValue]? = nil, summary: String,
              at: Double = 0, via: String = "app") {
    self.action = action; self.option = option; self.selected = selected; self.values = values; self.summary = summary
    self.at = at; self.via = via
  }
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    action = (try? c.decode(String.self, forKey: .action)) ?? "option"
    option = try? c.decodeIfPresent(String.self, forKey: .option)
    selected = try? c.decodeIfPresent([String].self, forKey: .selected)
    values = try? c.decodeIfPresent([String: JSONValue].self, forKey: .values)
    summary = (try? c.decode(String.self, forKey: .summary)) ?? ""
    at = (try? c.decode(Double.self, forKey: .at)) ?? 0
    via = (try? c.decode(String.self, forKey: .via)) ?? "app"
  }
}

/// What the owner sends to answer a card.
public struct CardReply: Hashable, Sendable {
  public var action: String
  public var option: String?
  public var selected: [String]
  public var values: [String: JSONValue]
  public init(action: String, option: String? = nil, selected: [String] = [], values: [String: JSONValue] = [:]) {
    self.action = action; self.option = option; self.selected = selected; self.values = values
  }

  /// The answer bubble's text, as the server words it ("✓ Archive 12 of 40", "✓ Набросать 4 из 24", "Yes", "✕ Cancel").
  public func summary(for card: Card) -> String {
    switch action {
    case "cancel": return "✕ \(card.cancelLabel)"
    case "option": return card.options.first { $0.id == option }?.label ?? option ?? ""
    default:
      switch card.kind {
      case "checklist": return "✓ \(card.submitLabel) \(selected.count) \(card.isRussian ? "из" : "of") \(card.items.count)"
      case "choice": return card.options.first { $0.id == option }?.label ?? card.submitLabel
      default: return "✓ \(card.submitLabel)"
      }
    }
  }

  func json(for card: Card) -> [String: Any] {
    var b: [String: Any] = ["action": action]
    if let option { b["option"] = option }
    if action == "submit", card.kind == "checklist" { b["selected"] = selected }
    if action == "submit", card.kind == "form", let d = try? JSONEncoder().encode(values),
       let o = try? JSONSerialization.jsonObject(with: d) { b["values"] = o }
    return b
  }
}

/// A file in the owner's chats (GET /api/v1/files).
public struct FileItem: Codable, Hashable, Sendable, Identifiable {
  public var fileId: String
  public var name: String = "file"
  public var mimeType: String = "application/octet-stream"
  public var size: Int64 = 0
  public var kind: String = "document"
  public var width: Int = 0
  public var height: Int = 0
  public var duration: Int = 0
  public var missing: Bool = false
  public var chatId: Int64 = 0
  public var chatTitle: String = ""
  public var messageId: Int64 = 0
  public var date: TimeInterval = 0
  public var from: String = "owner"
  /// The gateway's kind of file (image, pdf, document, audio, video, archive, other); `fileType` reads it.
  public var type: String?
  public var id: String { "\(fileId)-\(chatId)-\(messageId)" }
  public var isImage: Bool { mimeType.hasPrefix("image/") }

  public init(fileId: String, name: String, mimeType: String, size: Int64, kind: String, chatId: Int64, chatTitle: String,
              messageId: Int64, date: TimeInterval, from: String) {
    self.fileId = fileId; self.name = name; self.mimeType = mimeType; self.size = size; self.kind = kind; self.chatId = chatId
    self.chatTitle = chatTitle; self.messageId = messageId; self.date = date; self.from = from
  }

  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    fileId = try c.decode(String.self, forKey: .fileId)
    name = (try? c.decode(String.self, forKey: .name)) ?? "file"
    mimeType = (try? c.decode(String.self, forKey: .mimeType)) ?? "application/octet-stream"
    size = (try? c.decode(Int64.self, forKey: .size)) ?? 0
    kind = (try? c.decode(String.self, forKey: .kind)) ?? "document"
    width = (try? c.decode(Int.self, forKey: .width)) ?? 0
    height = (try? c.decode(Int.self, forKey: .height)) ?? 0
    duration = (try? c.decode(Int.self, forKey: .duration)) ?? 0
    missing = (try? c.decode(Bool.self, forKey: .missing)) ?? false
    chatId = (try? c.decode(Int64.self, forKey: .chatId)) ?? 0
    chatTitle = (try? c.decode(String.self, forKey: .chatTitle)) ?? ""
    messageId = (try? c.decode(Int64.self, forKey: .messageId)) ?? 0
    date = (try? c.decode(TimeInterval.self, forKey: .date)) ?? 0
    from = (try? c.decode(String.self, forKey: .from)) ?? "owner"
    type = try? c.decode(String.self, forKey: .type)
  }
}

/// A starred message (GET /api/v1/favourites).
public struct Favourite: Codable, Hashable, Sendable, Identifiable {
  public var chatId: Int64
  public var chatTitle: String = ""
  public var favouritedAt: TimeInterval = 0
  public var message: Message
  public var id: String { "\(chatId)-\(message.id)" }
  public init(chatId: Int64, chatTitle: String, favouritedAt: TimeInterval, message: Message) {
    self.chatId = chatId; self.chatTitle = chatTitle; self.favouritedAt = favouritedAt; self.message = message
  }
  public init(from d: Decoder) throws {
    let c = try d.container(keyedBy: CodingKeys.self)
    chatId = try c.decode(Int64.self, forKey: .chatId)
    chatTitle = (try? c.decode(String.self, forKey: .chatTitle)) ?? ""
    favouritedAt = (try? c.decode(TimeInterval.self, forKey: .favouritedAt)) ?? 0
    message = try c.decode(Message.self, forKey: .message)
    message.chatId = chatId
  }
}

/// A Files filter: everything, or one kind.
public enum FileKind: String, CaseIterable, Sendable, Identifiable {
  case all, photo, video, document, audio
  /// Meeting transcripts as text files (from Meeting Sync, not from chats).
  case transcripts
  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .all: String(localized: "All")
    case .photo: String(localized: "Photos")
    case .video: String(localized: "Videos")
    case .document: String(localized: "Documents")
    case .audio: String(localized: "Audio")
    case .transcripts: String(localized: "Transcripts")
    }
  }
}
