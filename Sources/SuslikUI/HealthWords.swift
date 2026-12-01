import Foundation
import SuslikKit

// feature: graphs.debug, memory.page
/// The words for a source of his memory and its health, in his language: the Memory page's and data health's on both apps.
public enum HealthWords {
  /// "Nov 11" from an ISO date.
  public static func day(_ iso: String) -> String { When.isoDay(iso) }

  public static func backupBehind(_ s: GraphHealth.Source) -> String {
    let name = source(s.id, label: s.label)
    guard let days = s.dataAgeDays, days >= 1 else { return String(localized: "\(name) backup is behind") }
    return String(localized: "\(name) backup is \(Int(days.rounded())) days behind")
  }

  public static func source(_ id: String, label: String) -> String {
    let t = source(id)
    return t == id ? label : t
  }

  /// A source's name. An extension's is its description's title (the server's list, else the bundled catalogue:
  /// Extensions.described); the legacy connections and the platform's own sources keep theirs here until they are
  /// migrated.
  public static func source(_ id: String) -> String {
    if let title = Extensions.described(id)?.title, !title.isEmpty { return title }
    return switch id {
    case "whatsapp": String(localized: "WhatsApp chats")
    case "wagroups": String(localized: "WhatsApp groups")
    case "gmail": String(localized: "Gmail")
    case "calendar": String(localized: "Google Calendar")
    case "contacts": String(localized: "Google Contacts")
    case "telegram": String(localized: "Telegram")
    case "groups": String(localized: "Telegram groups")
    case "email": String(localized: "Email")
    case "meetings": String(localized: "Meetings")
    case "assistant": String(localized: "Suslik's chat")
    case "location": String(localized: "Locations")
    case "notes": String(localized: "Notes")
    case "other": String(localized: "Other")
    default: id
    }
  }
}
