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

  /// "Telegram memory is 8 days behind" (new data is backed up, not in memory yet) or "Telegram backup is 8 days
  /// behind" (the backup itself brought nothing newer). N is how old memory's newest data is, either way.
  public static func behind(_ s: GraphHealth.Source, setup: MemorySource? = nil) -> String {
    guard memoryBehind(s, setup: setup) else { return backupBehind(s) }
    let name = source(s.id, label: s.label)
    guard let days = s.dataAgeDays, days >= 1 else { return String(localized: "\(name) memory is behind") }
    return String(localized: "\(name) memory is \(Int(days.rounded())) days behind")
  }

  /// Whether it is memory that lags, not the backup, from the simplest thing that tells:
  /// 1. the source's own reason (memory/sources' `behind`): not fed, waiting for a higher priority, or feeding off is
  ///    memory; a backup off, failed or with nothing new is the backup;
  /// 2. else the backup's newest day against memory's: the backup has newer days, so memory lags;
  /// 3. else data health alone: the last import into memory is old too (a day or more), so the import is what stopped;
  ///    an import that wrote lately but found nothing newer means the backup brought nothing new.
  /// With nothing to go by, the backup (as before).
  public static func memoryBehind(_ s: GraphHealth.Source, setup: MemorySource? = nil) -> Bool {
    switch setup?.behind?.reason {
    case "not-fed", "priority", "memory-off": return true
    case "backup-off", "backup-failed", "phone-backup", "nothing-new": return false
    default: break
    }
    if let backed = setup?.backup?.newest.map({ String($0.prefix(10)) }), backed.count == 10,
       let inMemory = s.newest.map({ String($0.prefix(10)) }), inMemory.count == 10 {
      return backed > inMemory
    }
    if let wrote = s.ageDays { return wrote >= 1 }
    return false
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
