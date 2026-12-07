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

  /// A part of data health by its id: a memory source's one name (`name`), or a part of the graph of its own (Telegram's
  /// groups apart from its chats, the assistant's chat). An extension's is its description's title.
  public static func source(_ id: String) -> String {
    return switch id {
    case "whatsapp": String(localized: "WhatsApp chats")
    case "wagroups": String(localized: "WhatsApp groups")
    case "groups": String(localized: "Telegram groups")
    case "email": String(localized: "Email")
    case "assistant": String(localized: "Suslik's chat")
    default: name(id)
    }
  }

  /// A memory source's one name, on every surface that shows it (its sheet, Data health, the import, the phone): this
  /// table only (OneSourceGuardTests). An extension's is its description's title (the server's list, else the bundled
  /// catalogue: Extensions.described); else the server's label, else its id. Data health said "Notes" where its sheet
  /// said "Notes and diary" (5 Dec 2026).
  public static func name(_ id: String, label: String = "", bundle: Bundle = .main, locale: Locale = .current) -> String {
    if let title = Extensions.described(id)?.title, !title.isEmpty { return title }
    return switch id {
    case "telegram": "Telegram"
    case "whatsapp": "WhatsApp"
    case "gmail": "Gmail"
    case "calendar": String(localized: "Google Calendar", bundle: bundle, locale: locale)
    case "contacts": String(localized: "Google Contacts", bundle: bundle, locale: locale)
    case "meetings": String(localized: "Recorded meetings", bundle: bundle, locale: locale)
    case "location": String(localized: "Google Maps timeline", bundle: bundle, locale: locale)
    case "notes": String(localized: "Notes and diary", bundle: bundle, locale: locale)
    case "other": String(localized: "Everything else in memory", bundle: bundle, locale: locale)
    default: label.isEmpty ? id : label
    }
  }

  /// A memory source's one name.
  public static func name(_ s: MemorySource) -> String { name(s.id, label: s.label) }

  /// A source's state in plain words, and its badge's tone: one set of words for its sheet, Data health's cards and
  /// the phone. ok / stale / off / manual / outside / waiting as the server says them (docs/API.md "Memory sources");
  /// a word this app does not know is shown as it is, never as "Up to date".
  public static func status(_ status: String, inGraph: Bool = true, id: String = "") -> (text: String, tone: SecretsBadge.Tone) {
    switch status {
    // Suslik's own chats are added as they are written; any other `manual` source was imported once by hand.
    case "manual" where id == "assistant": (String(localized: "Added as you chat · always up to date"), .good)
    case "ok": (String(localized: "Up to date"), .good)
    case "stale": inGraph ? (String(localized: "Behind"), .warn) : (String(localized: "Not in memory yet"), .warn)
    case "waiting": (String(localized: "Not in memory yet"), .busy)
    case "off": (String(localized: "Off"), .off)
    // The graph's `manual`: Suslik's own chats are added as they are written; anything else was imported once by hand.
    case "manual" where id == "assistant": (String(localized: "Added as you chat · always up to date"), .good)
    case "manual": (String(localized: "Imported once · not updated automatically"), .off)
    case "outside": (String(localized: "Looked up when you ask"), .off)
    default: (status.isEmpty ? String(localized: "Up to date") : status.prefix(1).uppercased() + status.dropFirst(), status.isEmpty ? .good : .off)
    }
  }

  /// The title of a source's last-run row, the same on the Mac sheet and the iPhone screen (and Android's
  /// MemorySources.lastRunTitle): "Last fed" for feeding memory, "Last backup" or "Last sync" for its backup.
  public enum RunRow { case feed, backup, sync }
  public static func lastRunTitle(_ row: RunRow) -> String {
    switch row {
    case .feed: String(localized: "Last fed")
    case .backup: String(localized: "Last backup")
    case .sync: String(localized: "Last sync")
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
    case .direct: (String(localized: "Looked up when you ask"), .off)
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
    case "trip": String(localized: "\(n) trips")
    case "chat": String(localized: "\(n) chats")
    case "message": String(localized: "\(n) messages")
    case "contact": String(localized: "\(n) contacts")
    default: String(localized: "\(n) items")
    }
  }

  // MARK: a whole state (SourceState): the badge, the count, the why and the schedule every screen says

  /// Its feed's words; behind by how much its newest data is ("8 days behind").
  public static func feed(_ st: SourceState) -> (text: String, tone: SecretsBadge.Tone) {
    if st.feed == .behind, let n = st.newest, let d = daysBehind(n) { return (d, .warn) }
    return feed(st.feed)
  }

  /// THE word for a source, on every surface (Sources rows, Data health tiles, the catalog's cards, its own page, the
  /// phone's list and page): its state's feed, but "Not connected" (grey) while the service it comes from is not
  /// connected (nothing new can come, so never "Up to date"), and "Importing" while its history is still read in.
  public static func badge(_ st: SourceState, reading: (done: Int, total: Int)?, unconnected: String?) -> (text: String, tone: SecretsBadge.Tone) {
    if unconnected != nil, [.current, .waiting, .behind, .running].contains(st.feed) { return (String(localized: "Not connected"), .off) }
    return feed(st, reading: reading)
  }

  /// The same, for a source as the app last read it (MemorySourceStates: the import's progress, its connection).
  @MainActor public static func badge(_ s: MemorySource) -> (text: String, tone: SecretsBadge.Tone) {
    badge(s.state, reading: MemorySourceStates.reading(s.id), unconnected: MemorySourceStates.unconnected(s))
  }

  /// "Meeting notes not connected · 394 meetings in memory": what a source whose service is not connected says under
  /// its word.
  public static func notConnected(_ service: String, _ st: SourceState) -> String {
    [String(localized: "\(service) not connected"), count(st).map { st.count > 0 ? String(localized: "\($0) in memory") : $0 }]
      .compactMap { $0 }.joined(separator: " · ")
  }

  /// Its feed's words beside a history still being read in (done of total): "Importing", never "Up to date" (Android's
  /// rule too); a state that is not current keeps its own word.
  public static func feed(_ st: SourceState, reading: (done: Int, total: Int)?) -> (text: String, tone: SecretsBadge.Tone) {
    if st.feed == .current, let r = reading, r.done < r.total { return (String(localized: "Importing"), .busy) }
    return feed(st)
  }

  /// "8 days behind", from its newest data; nil under a day.
  static func daysBehind(_ newest: Date) -> String? {
    let days = Int(Date().timeIntervalSince(newest) / 86_400)
    return days >= 1 ? String(localized: "\(days) days behind") : nil
  }

  /// What is in memory in its own unit: "12,000 conversations"; "Nothing in memory yet" at 0; nil for a source read
  /// directly (never stored).
  public static func count(_ st: SourceState) -> String? {
    if st.feed == .direct { return nil }
    return st.count > 0 ? count(st.count, st.unit) : String(localized: "Nothing in memory yet")
  }

  /// Where there is room (a tooltip): what its word means, or why it is as it is.
  public static func help(_ st: SourceState) -> String {
    switch st.feed {
    case .upload: noScheduleHelp
    case .onSave: onSaveHelp
    default: why(st) ?? ""
    }
  }

  /// One plain sentence on why it is as it is (the server's), with the stray line breaks of server text joined.
  public static func why(_ st: SourceState) -> String? { st.why.map(PlainText.flow) }

  /// "Every 30 minutes", "Daily at 12:00 and 18:00", in this device's zone and clock; nil when the server says none.
  public static func schedule(_ st: SourceState) -> String? { schedule(st.schedule) }

  /// What Memory's list says of its sources' health in one line (the Mac's list, the iPhone's header): a failed run
  /// named ("Gmail: Failed"); with the import paused or stalled, "Paused · Telegram is behind" or "Paused · 4 sources
  /// behind"; three or more behind, "3 sources behind"; else the one behind, named; never a long list.
  public static func lookSummary(_ sources: [MemorySource], importState: MemoryImport.State?) -> String {
    let looks = sources.filter(\.state.needsLook)
    if let f = looks.first(where: { $0.state.feed == .failed }) {
      return String(localized: "\(source(f.id, label: f.label)): \(feed(f.state).text)")
    }
    guard let first = looks.first else { return String(localized: "Every source is up to date") }
    let name = source(first.id, label: first.label)
    switch importState {
    case .paused?: return looks.count == 1 ? String(localized: "Paused · \(name) is behind") : String(localized: "Paused · \(looks.count) sources behind")
    case .stalled?: return looks.count == 1 ? String(localized: "Stalled · \(name) is behind") : String(localized: "Stalled · \(looks.count) sources behind")
    default: return looks.count >= 3 ? String(localized: "\(looks.count) sources behind") : String(localized: "\(name): \(feed(first.state).text)")
    }
  }

  /// A backup's schedule: its `plan` in this device's zone; an older server's text without its clock times (those are
  /// the server's zone): "daily at 12:00" is "Daily". nil when there is no job.
  public static func schedule(_ b: MemorySource.Backup) -> String? {
    if let p = schedule(b.plan) { return p }
    let plain = b.schedule.replacingOccurrences(of: #"\s*(at|@)\s*\d{1,2}:\d{2}(\s*(,|and)\s*\d{1,2}:\d{2})*(\s*[AaPp][Mm])?"#, with: "",
                                                options: .regularExpression).trimmingCharacters(in: .whitespaces)
    return plain.isEmpty ? nil : plain.prefix(1).uppercased() + plain.dropFirst()
  }

  /// A schedule as data in words, through the one time helper (When.schedule): "Every 30 minutes", "Daily at 12:00".
  public static func schedule(_ plan: SourceState.Schedule?) -> String? {
    switch plan {
    case .every(let s)?: When.schedule(every: s)
    case .daily(let times)?: When.schedule(daily: times.map(\.timeIntervalSince1970))
    case nil: nil
    }
  }


  /// What "Imported once · not updated automatically" means, where there is room to say it (a tooltip).
  public static let noScheduleHelp = String(localized: "Imported by hand once; nothing updates it on its own, so it is never behind.")
  /// What "Added as you chat · always up to date" means.
  public static let onSaveHelp = String(localized: "Each message goes into memory as it is saved, so it is never behind.")

}
