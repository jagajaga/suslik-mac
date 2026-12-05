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
    case "other": String(localized: "Everything else in memory")
    default: id
    }
  }

  /// A source's state in plain words, and its badge's tone: one set of words for its sheet, Data health's cards and
  /// the phone. ok / stale / off / manual / outside / waiting as the server says them (docs/API.md "Memory sources");
  /// a word this app does not know is shown as it is, never as "Up to date".
  public static func status(_ status: String, inGraph: Bool = true, id: String = "") -> (text: String, tone: SecretsBadge.Tone) {
    switch status {
    case "ok": (String(localized: "Up to date"), .good)
    case "stale": inGraph ? (String(localized: "Behind"), .warn) : (String(localized: "Not in memory yet"), .warn)
    case "waiting": (String(localized: "Not in memory yet"), .busy)
    case "off": (String(localized: "Off"), .off)
    // The graph's `manual`: Suslik's own chats are added as they are written; anything else was imported once by hand.
    case "manual" where id == "assistant": (String(localized: "Added as you chat · always up to date"), .good)
    case "manual": (String(localized: "Imported once · not updated automatically"), .off)
    case "outside": (String(localized: "Read directly"), .off)
    default: (status.isEmpty ? String(localized: "Up to date") : status.prefix(1).uppercased() + status.dropFirst(), status.isEmpty ? .good : .off)
    }
  }

  /// A source's memory state (`state.feed`) in plain words, and its badge's tone: the words every screen uses.
  public static func feed(_ f: MemorySource.FeedState.Feed) -> (text: String, tone: SecretsBadge.Tone) {
    switch f {
    case .current: (String(localized: "Up to date"), .good)
    case .behind: (String(localized: "Behind"), .warn)
    case .failed: (String(localized: "Failed"), .bad)
    case .waiting: (String(localized: "Not in memory yet"), .busy)
    case .running: (String(localized: "Feeding now"), .busy)
    case .off: (String(localized: "Off"), .off)
    // The same words as Android's (MemorySources / GraphText).
    case .upload: (String(localized: "Imported once · not updated automatically"), .off)
    case .onSave: (String(localized: "Added as you chat · always up to date"), .good)
    case .direct: (String(localized: "Read directly"), .off)
    }
  }

  /// "3 days", "1 conversation", "12,000 threads": a count in what one counted thing is (`state.unit`).
  public static func count(_ n: Int, _ unit: String) -> String {
    switch unit {
    case "conversation": String(localized: "\(n) conversations")
    case "thread": String(localized: "\(n) threads")
    case "meeting": String(localized: "\(n) meetings")
    case "day": String(localized: "\(n) days")
    case "note": String(localized: "\(n) notes")
    default: String(localized: "\(n) items")
    }
  }

  /// What "Imported once · not updated automatically" means, where there is room to say it (a tooltip).
  public static let noScheduleHelp = String(localized: "Imported by hand once; nothing updates it on its own, so it is never behind.")
  /// What "Added as you chat · always up to date" means.
  public static let onSaveHelp = String(localized: "Each message goes into memory as it is saved, so it is never behind.")

  // MARK: an action's line (Feed Now, Back Up Now, Remove), on the Mac's sheet and the iPhone's page

  /// The request's state, its badge: "Queued", "Running", "Done", "Failed"; an older server's "done" that only
  /// means the job was asked to start says "Started".
  public static func requestBadge(_ r: MemorySource.Request) -> (text: String, tone: SecretsBadge.Tone) {
    switch r.state {
    case .queued: (String(localized: "Queued"), .off)
    case .running: (String(localized: "Running"), .busy)
    case .done: r.onlyStarted ? (String(localized: "Started"), .busy) : (String(localized: "Done"), .good)
    case .failed: (String(localized: "Failed"), .bad)
    }
  }

  /// What follows the badge, the times in this device's own time zone: "starts within a minute"; "since 18:25";
  /// "18:26 · added 12", "18:26 · nothing new", "18:26 · <the server's words>"; "18:26: <why it failed>".
  public static func requestText(_ r: MemorySource.Request, now: Date = Date()) -> String {
    let at = When.clock(r.at, now: now)
    switch r.state {
    case .queued: return String(localized: "Starts within a minute")
    case .running:
      let since = When.clock(r.started ?? r.at, now: now)
      if !r.message.isEmpty, r.started == nil { return r.message }      // a removal's own step ("removing")
      return since.isEmpty ? String(localized: "On your server now") : String(localized: "Since \(since)")
    case .done:
      if r.onlyStarted { return at }
      let what: String = switch r.added {
      case .some(0): r.reason.map { String(localized: "nothing new: \($0)") }
        ?? (r.message.isEmpty || r.message == "nothing new" ? String(localized: "nothing new") : r.message)   // an older server's words
      case .some(let n): r.unit.map { String(localized: "added \(HealthWords.count(n, $0))") } ?? String(localized: "added \(n)")
      case nil where r.resultSaid: r.reason ?? ""      // it did not say how much: when it ended, nothing invented
      default: r.reason ?? r.message
      }
      return [at, what].filter { !$0.isEmpty }.joined(separator: " · ")
    case .failed:
      let why = r.reason ?? r.message
      return at.isEmpty ? why : why.isEmpty ? at : "\(at): \(why)"
    }
  }

}
