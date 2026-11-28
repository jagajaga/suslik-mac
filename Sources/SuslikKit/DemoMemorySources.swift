import Foundation

// feature: memory.sources
/// The demo's Memory ▸ source setup: the gateway's `/api/v1/memory/sources` routes in memory. The sources are a neutral
/// server's (invented accounts and groups), moved to today, with the demo graph's own numbers for what it has (Telegram,
/// Gmail, meetings, notes, the stray namespaces) so a Data health card and its sheet say the same. Settings change at
/// once; an action is queued, runs and is done a few looks later, as the host does it at its next minute.
public struct DemoMemorySources: Sendable {
  struct Settings: Sendable {
    var memory: Bool?
    /// Some(nil): set back to everything.
    var since: String??
    var priority: String?
    var backup: Bool?
  }

  struct Request: Sendable {
    var id: String
    var action: String
    var state: String
    var message = ""
    var at: TimeInterval
    var namespaces: [String] = []
    /// Looks left before it moves on (queued → running → done).
    var polls = 1
  }

  var settings: [String: Settings] = [:]
  var requests: [String: [String: Request]] = [:]
  /// Sources removed from memory, and the stray namespaces removed.
  var removed: Set<String> = []
  var removedNamespaces: Set<String> = []
  /// A backup or feed asked for and done: its run is now.
  var ran: [String: [String: TimeInterval]] = [:]
  var counter = 0

  /// When the neutral answer was written: its times are moved to now by the difference.
  static let written: TimeInterval = 1_795_686_862

  /// For the captures: [id]'s [action] shown in [state] at once.
  mutating func show(_ id: String, _ action: String, _ state: String, now: TimeInterval) {
    counter += 1
    requests[id, default: [:]][action] = Request(id: "demo\(counter)", action: action, state: state,
                                                 message: state == "failed" ? "The backup could not reach Telegram. It tries again at its next run." : "",
                                                 at: now, polls: 99)
  }

  // MARK: the routes

  mutating func handle(_ method: String, _ path: String, body: Data?, health: GraphHealth?, now: Date) throws -> Data {
    let p = path.split(separator: "/").map(String.init)   // api v1 memory sources [id] [action]
    guard p.count >= 4, p[2] == "memory", p[3] == "sources" else { throw err(404, "Not found") }
    let t = now.timeIntervalSince1970
    if method == "GET" { settle(t) }
    switch (method, p.count) {
    case ("GET", 4):
      return json(["sources": list(health, now: now), "updated": t - 40, "generatedAt": ISO8601DateFormatter().string(from: now)])
    case ("GET", 5):
      return json(try one(p[4], health, now: now))
    case ("PUT", 5):
      try update(p[4], body, health, now: now)
      return json(try one(p[4], health, now: now))
    case ("POST", 6):
      let r = try act(p[4], p[5], body, health, now: now)
      return json(["request": ["id": r.id, "state": r.state], "source": try one(p[4], health, now: now)])
    default:
      throw err(404, "Not found")
    }
  }

  func one(_ id: String, _ health: GraphHealth?, now: Date) throws -> [String: Any] {
    guard let s = list(health, now: now).first(where: { $0["id"] as? String == id }) else { throw err(404, "This server does not have that source") }
    return s
  }

  /// Every source as the server shapes it, with what he changed here.
  func list(_ health: GraphHealth?, now: Date) -> [[String: Any]] {
    let base = (try? JSONSerialization.jsonObject(with: Data(Self.neutral.utf8)) as? [String: Any])?["sources"] as? [[String: Any]] ?? []
    let shift = now.timeIntervalSince1970 - Self.written
    let days = Int((shift / 86_400).rounded())
    return base.map { shape($0, shift: shift, days: days, health: health, now: now) }
  }

  private func shape(_ raw: [String: Any], shift: TimeInterval, days: Int, health: GraphHealth?, now: Date) -> [String: Any] {
    var s = raw
    let id = s["id"] as? String ?? ""
    func day(_ v: Any?) -> Any {
      guard let d = v as? String, let date = SourceDay.date(d, calendar: Self.utc) else { return v ?? "" }
      return SourceDay.string(date.addingTimeInterval(Double(days) * 86_400), calendar: Self.utc)
    }
    func run(_ v: Any?) -> Any {
      guard var r = v as? [String: Any], let at = r["at"] as? Double else { return v ?? NSNull() }
      r["at"] = at + shift
      return r
    }
    s["oldest"] = day(s["oldest"]); s["newest"] = day(s["newest"])

    // What the demo graph has of it: its numbers and its state, as the server joins them.
    let graph = (health?.sources ?? []).filter { Self.graphIds[id]?.contains($0.id) == true }
    if !graph.isEmpty {
      s["episodes"] = graph.reduce(0) { $0 + $1.episodes }
      s["oldest"] = graph.compactMap { $0.oldest.map { String($0.prefix(10)) } }.min() ?? s["oldest"]
      s["newest"] = graph.compactMap { $0.newest.map { String($0.prefix(10)) } }.max() ?? s["newest"]
      if graph.contains(where: \.isStale) {
        s["status"] = "stale"
        let behind = Int((graph.compactMap(\.dataAgeDays).max() ?? 1).rounded())
        s["behind"] = ["reason": "not-fed", "text": "\(EnglishCount.of(behind, "day")) are backed up but not in memory yet.",
                       "fix": ["action": "feed-now", "label": "Feed now"]]
      } else if graph.allSatisfy(\.isOff) {
        // Its history is not imported yet (Settings ▸ Connections): nothing is fed.
        s["status"] = "off"
      } else if let st = graph.first?.status {
        s["status"] = st
      }
    }

    if var m = s["memory"] as? [String: Any] {
      m["lastRun"] = run(m["lastRun"])
      if let at = ran[id]?["memory"] { m["lastRun"] = ["at": at, "ok": true, "running": false, "message": ""] }
      let set = settings[id]
      let historyOff = s["status"] as? String == "off"
      if m["on"] is Bool {
        let on = set?.memory ?? !historyOff
        m["on"] = on
        m["canFeedNow"] = on && requests[id]?["remove"].map { $0.state == "queued" || $0.state == "running" } != true
        if !on {
          s["status"] = "off"
          s["behind"] = NSNull()
        }
      }
      if m["sinceOffered"] as? Bool == true, let since = set?.since { m["since"] = since.map { $0 as Any } ?? NSNull() }
      if m["priority"] is String, let pr = set?.priority { m["priority"] = pr }
      if removed.contains(id) {
        s["episodes"] = 0; s["oldest"] = ""; s["newest"] = ""
        m["canRemove"] = false
      }
      if id == "other" {
        let ns = (s["namespaces"] as? [[String: Any]] ?? []).filter { !removedNamespaces.contains($0["ns"] as? String ?? "") }
        s["namespaces"] = ns
        s["episodes"] = ns.reduce(0) { $0 + ($1["episodes"] as? Int ?? 0) }
        m["canRemove"] = !ns.isEmpty
      }
      s["memory"] = m
    }
    if var b = s["backup"] as? [String: Any] {
      b["lastRun"] = run(b["lastRun"])
      if let at = ran[id]?["backup"] { b["lastRun"] = ["at": at, "ok": true, "running": false, "message": ""] }
      b["newest"] = day(b["newest"])
      if let phones = b["phones"] as? [[String: Any]] {
        b["phones"] = phones.map { var p = $0; p["backupDate"] = day(p["backupDate"]); return p }
      }
      let on = settings[id]?.backup ?? (b["on"] as? Bool ?? true)
      b["on"] = on
      b["canRunNow"] = on
      s["backup"] = b
      if !on, s["status"] as? String != "off" {
        let word = b["word"] as? String ?? "backup"
        s["status"] = "stale"
        s["behind"] = ["reason": "backup-off", "text": "The \(word) is paused, so there is nothing new to feed.",
                       "fix": ["action": "backup-on", "label": "Resume the \(word)"]]
      }
    }
    // WhatsApp's phone: its last backup, said as the server says it.
    if id == "whatsapp", var behind = s["behind"] as? [String: Any], behind["reason"] as? String == "phone-backup",
       let phones = (s["backup"] as? [String: Any])?["phones"] as? [[String: Any]],
       let last = phones.filter({ $0["needsKey"] as? Bool != true }).compactMap({ $0["backupDate"] as? String }).max(),
       let date = SourceDay.date(last, calendar: Self.utc) {
      let f = DateFormatter()
      f.locale = Locale(identifier: "en_GB"); f.timeZone = Self.utc.timeZone; f.dateFormat = "d MMM"
      behind["text"] = "Your phone last backed up WhatsApp to Google Drive on \(f.string(from: date)). On the phone: WhatsApp ▸ Settings ▸ Chats ▸ Chat backup ▸ Back up; the next import takes it."
      s["behind"] = behind
    }
    if let scope = s["scope"] as? [[String: Any]] {
      s["scope"] = scope.map { r -> [String: Any] in
        var r = r
        if let v = r["value"] as? String, v.count == 10, SourceDay.date(v, calendar: Self.utc) != nil { r["value"] = day(v) }
        return r
      }
    }
    var actions: [String: Any] = ["backup-now": NSNull(), "feed-now": NSNull(), "remove": NSNull()]
    for (a, r) in requests[id] ?? [:] {
      actions[a] = ["id": r.id, "state": r.state, "message": r.message, "at": r.at] as [String: Any]
    }
    s["actions"] = actions
    return s
  }

  // MARK: changes and actions

  mutating func update(_ id: String, _ body: Data?, _ health: GraphHealth?, now: Date) throws {
    let s = try one(id, health, now: now)
    guard let b = body.flatMap({ try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }), !b.isEmpty else { throw err(400, "Nothing to change") }
    let m = s["memory"] as? [String: Any]
    var set = settings[id] ?? Settings()
    for (k, v) in b {
      switch k {
      case "memory":
        guard m?["on"] is Bool else { throw err(400, "This source is not fed into memory by a job") }
        guard let on = v as? Bool else { throw err(400, "memory is true or false") }
        set.memory = on
      case "backup":
        guard s["backup"] is [String: Any] else { throw err(400, "This source has no backup or sync") }
        guard let on = v as? Bool else { throw err(400, "backup is true or false") }
        set.backup = on
      case "since":
        guard m?["sinceOffered"] as? Bool == true else { throw err(400, "This source has no start date") }
        if v is NSNull { set.since = .some(nil); continue }
        guard let d = v as? String, SourceDay.date(d, calendar: Self.utc) != nil else { throw err(400, "since is a date (YYYY-MM-DD) or null") }
        guard d <= SourceDay.string(now, calendar: Self.utc) else { throw err(400, "since cannot be in the future") }
        set.since = .some(d)
      case "priority":
        guard m?["priority"] is String else { throw err(400, "This source has no priority") }
        guard let pr = v as? String, ["high", "normal", "low"].contains(pr) else { throw err(400, "priority is high, normal, low") }
        set.priority = pr
      default:
        throw err(400, "Unknown setting \(k)")
      }
    }
    settings[id] = set
  }

  mutating func act(_ id: String, _ action: String, _ body: Data?, _ health: GraphHealth?, now: Date) throws -> Request {
    let s = try one(id, health, now: now)
    let m = s["memory"] as? [String: Any]
    let b = body.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
    var namespaces: [String] = []
    switch action {
    case "backup-now":
      guard let backup = s["backup"] as? [String: Any] else { throw err(400, "This source has no backup or sync") }
      guard backup["on"] as? Bool == true else { throw err(409, "The \(backup["word"] as? String ?? "backup") is paused: resume it first") }
    case "feed-now":
      guard m?["on"] is Bool else { throw err(400, "This source is fed by hand") }
      guard m?["on"] as? Bool == true else { throw err(409, "Feeding into memory is off: turn it on first") }
    case "remove":
      guard m != nil else { throw err(400, "This source is not in memory") }
      if let r = requests[id]?["remove"], r.state == "queued" || r.state == "running" { throw err(409, "A removal is already under way") }
      if id == "other" {
        let known = Set((s["namespaces"] as? [[String: Any]] ?? []).compactMap { $0["ns"] as? String })
        guard let ns = b["namespaces"] as? [String], !ns.isEmpty, ns.allSatisfy(known.contains) else {
          throw err(400, "Only namespaces outside the named sources can be removed here")
        }
        namespaces = ns
      } else if m?["on"] is Bool {
        settings[id, default: Settings()].memory = false
      }
    default:
      throw err(404, "No such action")
    }
    counter += 1
    let r = Request(id: "demo\(counter)", action: action, state: "queued", at: now.timeIntervalSince1970, namespaces: namespaces)
    requests[id, default: [:]][action] = r
    return r
  }

  /// Each look moves an action on: queued → running → done (a remove then empties the source).
  mutating func settle(_ t: TimeInterval) {
    for (id, actions) in requests {
      for (a, var r) in actions where r.state == "queued" || r.state == "running" {
        guard r.polls <= 0 else { r.polls -= 1; requests[id]?[a] = r; continue }
        if r.state == "queued" {
          r.state = "running"; r.polls = 1
        } else {
          r.state = "done"
          switch a {
          case "backup-now": ran[id, default: [:]]["backup"] = t; r.message = "Backed up."
          case "feed-now": ran[id, default: [:]]["memory"] = t; r.message = "Fed into memory."
          default:
            if id == "other" { removedNamespaces.formUnion(r.namespaces) } else { removed.insert(id) }
            r.message = "Removed from memory."
          }
        }
        requests[id]?[a] = r
      }
    }
  }

  // MARK: the catalog

  /// "Everything Суслик Has" for the demo graph's health: one entry per source, as the server lists them, so every
  /// sheet opens from the Memory page.
  func catalog(_ health: GraphHealth?, now: Date) -> [[String: Any]] {
    list(health, now: now).filter { $0["id"] as? String != "other" }.map { s in
      let id = s["id"] as? String ?? ""
      let episodes = s["episodes"] as? Int ?? 0
      let inGraph = s["kind"] as? String == "graph" && episodes > 0
      var e: [String: Any] = ["id": id, "label": s["label"] ?? id, "inGraph": inGraph, "graphSources": Array(Self.graphIds[id] ?? []).sorted(),
                              "episodes": episodes, "newest": s["newest"] ?? "", "oldest": s["oldest"] ?? "", "status": s["status"] ?? "ok",
                              "how": s["how"] ?? ""]
      e["note"] = s["how"]
      if let b = s["backup"] as? [String: Any], let at = (b["lastRun"] as? [String: Any])?["at"] as? Double {
        e["export"] = ["where": "vault/\(s["label"] as? String ?? id)", "lastWrite": ISO8601DateFormatter().string(from: Date(timeIntervalSince1970: at))]
      }
      return e
    }
  }

  /// The demo graph's sources each one gathers.
  static let graphIds: [String: Set<String>] = ["telegram": ["telegram", "groups"], "gmail": ["email"], "meetings": ["meetings"], "notes": ["notes"],
                                                "other": ["other"]]

  static let utc: Calendar = {
    var c = Calendar(identifier: .gregorian)
    c.timeZone = TimeZone(identifier: "UTC")!
    return c
  }()

  func err(_ status: Int, _ message: String) -> GatewayError {
    GatewayError(status: status, message: message, body: try? JSONSerialization.data(withJSONObject: ["error": message]))
  }

  func json(_ o: Any) -> Data { (try? JSONSerialization.data(withJSONObject: o)) ?? Data("{}".utf8) }

  /// A neutral server's answer (invented accounts and groups; docs/API.md "Memory sources").
  static let neutral = #"""
{
 "sources": [
  {
   "id": "telegram",
   "label": "Telegram",
   "kind": "graph",
   "status": "ok",
   "how": "Backed up daily and fed into the graph daily.",
   "episodes": 12345,
   "oldest": "2019-01-01",
   "newest": "2026-11-25",
   "memory": {
    "on": true,
    "since": null,
    "sinceOffered": true,
    "priority": "normal",
    "waitsFor": null,
    "schedule": "daily at 13:00",
    "lastRun": {
     "at": 1795608940,
     "message": "",
     "ok": true,
     "running": false
    },
    "canFeedNow": true,
    "canRemove": true
   },
   "backup": {
    "word": "backup",
    "on": true,
    "schedule": "daily at 12:00",
    "lastRun": {
     "at": 1795616535,
     "message": "",
     "ok": true,
     "running": false
    },
    "newest": "2026-11-25",
    "canRunNow": true
   },
   "scope": [
    {
     "id": "private",
     "label": "Private chats",
     "value": "all 120"
    },
    {
     "id": "groups",
     "label": "Groups of up to 25 people",
     "rule": "Groups with more than 25 people are not backed up (your rule).",
     "value": "40"
    },
    {
     "id": "groups-out",
     "items": [
      "Group 1 (30)",
      "Group 2 (31)",
      "Group 3 (32)",
      "Group 4 (33)",
      "Group 5 (34)",
      "Group 6 (35)"
     ],
     "label": "Groups over 25 people, left out",
     "value": "6"
    },
    {
     "id": "groups-kept",
     "items": [
      "Group 1 (30)",
      "Group 2 (31)",
      "Group 3 (32)",
      "Group 4 (33)",
      "Group 5 (34)",
      "Group 6 (35)"
     ],
     "label": "Big groups kept anyway",
     "value": "6"
    },
    {
     "id": "channels",
     "items": [],
     "label": "Channels you picked",
     "rule": "Channels are backed up only when picked (the bot's /chats).",
     "value": "0"
    }
   ],
   "behind": null,
   "connection": {
    "id": "telegram",
    "title": "Telegram account"
   },
   "upload": null,
   "notes": [
    "The schedule is fixed: memory is fed at 13:00, right after the 12:00 backup, so they run in order.",
    "Backups are kept for good: they are what memory is fed from again."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "whatsapp",
   "label": "WhatsApp",
   "kind": "graph",
   "status": "stale",
   "how": "Backed up daily from the phone's Google Drive backup and fed into the graph daily, newest months first; groups of more than 25 people stay out.",
   "episodes": 2345,
   "oldest": "2019-01-01",
   "newest": "2026-11-20",
   "memory": {
    "on": true,
    "since": null,
    "sinceOffered": true,
    "priority": "normal",
    "waitsFor": null,
    "schedule": "daily at 13:45",
    "lastRun": {
     "at": 1795657821,
     "message": "",
     "ok": true,
     "running": false
    },
    "canFeedNow": true,
    "canRemove": true
   },
   "backup": {
    "word": "backup",
    "on": true,
    "schedule": "daily at 13:00",
    "lastRun": {
     "at": 1795608294,
     "message": "",
     "ok": true,
     "running": false
    },
    "newest": "2026-11-20",
    "canRunNow": true,
    "phones": [
     {
      "backupDate": "2026-11-22",
      "needsKey": true,
      "phone": "…0001"
     },
     {
      "backupDate": "2026-09-01",
      "needsKey": true,
      "phone": "…0002"
     },
     {
      "backupDate": "2026-11-20",
      "needsKey": false,
      "phone": "…0003"
     }
    ]
   },
   "scope": [
    {
     "id": "chats",
     "label": "Private chats and small groups",
     "rule": "The backup keeps every chat of the phone's backup.",
     "value": "all"
    },
    {
     "id": "groups-out",
     "items": [
      "Group 1 (30)",
      "Group 2 (31)",
      "Group 3 (32)",
      "Group 4 (33)",
      "Group 5 (34)",
      "Group 6 (35)"
     ],
     "label": "Groups over 25 people, kept out of memory",
     "rule": "Groups with more than 25 people stay out of memory (your rule).",
     "value": "6"
    }
   ],
   "behind": {
    "reason": "phone-backup",
    "text": "Your phone last backed up WhatsApp to Google Drive on 20 Nov. On the phone: WhatsApp ▸ Settings ▸ Chats ▸ Chat backup ▸ Back up; the next import takes it.",
    "fix": null
   },
   "connection": {
    "id": "whatsapp",
    "title": "WhatsApp"
   },
   "upload": null,
   "notes": [
    "The backup reads your phone's WhatsApp backup on Google Drive: it is only as new as the phone's last backup.",
    "Backups are kept for good: they are what memory is fed from again."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "gmail",
   "label": "Gmail",
   "kind": "graph",
   "status": "ok",
   "how": "Imported and fed into the graph daily.",
   "episodes": 3456,
   "oldest": "2010-01-01",
   "newest": "2026-11-25",
   "memory": {
    "on": true,
    "since": null,
    "sinceOffered": false,
    "priority": "normal",
    "waitsFor": null,
    "schedule": "daily at 13:30",
    "lastRun": {
     "at": 1795611212,
     "message": "",
     "ok": true,
     "running": false
    },
    "canFeedNow": true,
    "canRemove": true
   },
   "backup": {
    "word": "backup",
    "on": true,
    "schedule": "daily at 13:30",
    "lastRun": {
     "at": 1795611212,
     "message": "",
     "ok": true,
     "running": false
    },
    "newest": "",
    "canRunNow": true,
    "accounts": [
     "me@example.org",
     "work@example.com"
    ]
   },
   "scope": [
    {
     "id": "filter",
     "label": "Kept",
     "rule": "Mail between people is kept: threads you wrote or took part in, mail from saved contacts and people, and dated commitments a service sent you (bookings, tickets, appointments). Bulk and machine mail is left out of the backup and of memory: mailing lists and newsletters, promotions and social updates, invitation and reply churn, and automated senders. Every thread left out is logged with its reason and can be brought back.",
     "value": ""
    },
    {
     "counts": [
      {
       "reason": "app/service notification",
       "threads": 4000
      },
      {
       "reason": "calendar",
       "threads": 3000
      },
      {
       "reason": "automated / bulk",
       "threads": 2000
      },
      {
       "reason": "transactional (receipt/billing/no-reply)",
       "threads": 1000
      },
      {
       "reason": "machine noise (cron/alert/self-note)",
       "threads": 400
      },
      {
       "reason": "unsubscribe request",
       "threads": 300
      },
      {
       "reason": "promotions/social",
       "threads": 200
      },
      {
       "reason": "automated sender",
       "threads": 100
      }
     ],
     "id": "dropped",
     "items": [
      "app/service notification: 4,000",
      "calendar: 3,000",
      "automated / bulk: 2,000",
      "transactional (receipt/billing/no-reply): 1,000",
      "machine noise (cron/alert/self-note): 400",
      "unsubscribe request: 300",
      "promotions/social: 200",
      "automated sender: 100"
     ],
     "label": "Left out",
     "value": "11,000"
    }
   ],
   "behind": null,
   "connection": {
    "id": "google",
    "title": "Gmail and Calendar"
   },
   "upload": null,
   "notes": [
    "No start date: the mail feeder cannot leave out older mail by date.",
    "The filter is not changed here: a thread it left out by mistake is brought back on the server (unfilter.py)."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "meetings",
   "label": "Recorded meetings",
   "kind": "graph",
   "status": "ok",
   "how": "Fed into the graph daily.",
   "episodes": 123,
   "oldest": "2019-01-01",
   "newest": "2026-11-20",
   "memory": {
    "on": true,
    "since": null,
    "sinceOffered": false,
    "priority": null,
    "waitsFor": null,
    "schedule": "daily at 05:15",
    "lastRun": {
     "at": 1795666624,
     "message": "",
     "ok": true,
     "running": false
    },
    "canFeedNow": true,
    "canRemove": true
   },
   "backup": null,
   "scope": [],
   "behind": null,
   "connection": {
    "id": "meetings",
    "title": "Meeting notes"
   },
   "upload": null,
   "notes": [
    "No separate backup: recordings and their notes already live in your vault."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "calendar",
   "label": "Google Calendar",
   "kind": "direct",
   "status": "outside",
   "how": "Exported to the vault every hour; Suslik reads it directly, it is not fed into the graph.",
   "episodes": 0,
   "oldest": "2026-06-01",
   "newest": "2026-11-15",
   "memory": null,
   "backup": {
    "word": "sync",
    "on": true,
    "schedule": "hourly",
    "lastRun": {
     "at": 1795683935,
     "message": "",
     "ok": true,
     "running": false
    },
    "newest": "",
    "canRunNow": true
   },
   "scope": [],
   "behind": null,
   "connection": {
    "id": "google",
    "title": "Gmail and Calendar"
   },
   "upload": null,
   "notes": [
    "Not fed into memory: Suslik reads your calendar directly, and Meetings uses it to name recordings."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "contacts",
   "label": "Google Contacts",
   "kind": "direct",
   "status": "outside",
   "how": "Synced daily into the people registry, which names people across sources; not fed into the graph.",
   "episodes": 0,
   "oldest": "2026-06-01",
   "newest": "2026-11-15",
   "memory": null,
   "backup": {
    "word": "sync",
    "on": true,
    "schedule": "daily at 06:20",
    "lastRun": {
     "at": 1795670576,
     "message": "",
     "ok": true,
     "running": false
    },
    "newest": "",
    "canRunNow": true
   },
   "scope": [],
   "behind": null,
   "connection": {
    "id": "google",
    "title": "Gmail and Calendar"
   },
   "upload": null,
   "notes": [
    "Not fed into memory: contacts live in the people registry, which names people across all your sources.",
    "Pausing the sync also stops new names reaching WhatsApp and meetings."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "location",
   "label": "Google Maps timeline",
   "kind": "graph",
   "status": "ok",
   "how": "Fed into the graph by itself whenever a Timeline export from the phone is sent to the assistant (Google Takeout no longer includes Timeline).",
   "episodes": 234,
   "oldest": "2019-01-01",
   "newest": "2026-11-15",
   "memory": {
    "on": true,
    "since": null,
    "sinceOffered": false,
    "priority": null,
    "waitsFor": null,
    "schedule": "every 15 minutes",
    "lastRun": {
     "at": 1795686730,
     "message": "",
     "ok": true,
     "running": false
    },
    "canFeedNow": true,
    "canRemove": true
   },
   "backup": null,
   "scope": [
    {
     "id": "uploads",
     "items": [],
     "label": "Timeline exports waiting",
     "value": "0"
    },
    {
     "id": "last",
     "label": "Last export",
     "value": "2026-11-15"
    }
   ],
   "behind": null,
   "connection": null,
   "upload": {
    "kind": "timeline",
    "help": "On your phone: Settings ▸ Location ▸ Location services ▸ Timeline ▸ Export Timeline data. Send the file here: it goes into memory within 15 minutes."
   },
   "notes": [
    "New data comes from a Timeline export you send: Google no longer puts Timeline in Takeout."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "notes",
   "label": "Notes and diary",
   "kind": "graph",
   "status": "manual",
   "how": "Fed into the graph by hand (notes-feeder); no daily job.",
   "episodes": 5,
   "oldest": "2021-01-01",
   "newest": "2021-01-02",
   "memory": {
    "on": null,
    "since": null,
    "sinceOffered": false,
    "priority": null,
    "waitsFor": null,
    "schedule": "",
    "lastRun": null,
    "canFeedNow": false,
    "canRemove": true
   },
   "backup": null,
   "scope": [
    {
     "id": "folders",
     "items": [
      "Diary"
     ],
     "label": "Folders fed into memory",
     "rule": "Notes go into memory by hand (notes-feeder), from these vault folders.",
     "value": "1"
    }
   ],
   "behind": null,
   "connection": null,
   "upload": null,
   "notes": [
    "Notes go into memory by hand (notes-feeder): there is no daily job to switch."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "garmin",
   "label": "Garmin",
   "kind": "direct",
   "status": "outside",
   "how": "Synced every 30 minutes for Suslik to read; not fed into the graph.",
   "episodes": 0,
   "oldest": "2026-06-01",
   "newest": "2026-11-15",
   "memory": null,
   "backup": {
    "word": "sync",
    "on": true,
    "schedule": "every 30 minutes",
    "lastRun": {
     "at": 1795685404,
     "message": "",
     "ok": true,
     "running": false
    },
    "newest": "",
    "canRunNow": true
   },
   "scope": [],
   "behind": null,
   "connection": null,
   "upload": null,
   "notes": [
    "Not fed into memory: Suslik reads health numbers directly, and a graph of facts does not suit them."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "slack",
   "label": "Slack",
   "kind": "direct",
   "status": "outside",
   "how": "Read live by Suslik; neither backed up nor fed into the graph.",
   "episodes": 0,
   "oldest": "2026-06-01",
   "newest": "2026-11-15",
   "memory": null,
   "backup": null,
   "scope": [],
   "behind": null,
   "connection": null,
   "upload": null,
   "notes": [
    "Read live when you ask: nothing is stored, so there is no backup to switch or to feed into memory.",
    "Its sign-in is in Settings ▸ Secrets."
   ],
   "namespaces": [],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  },
  {
   "id": "other",
   "label": "Other namespaces",
   "kind": "other",
   "status": "manual",
   "how": "",
   "episodes": 25,
   "oldest": "2026-06-01",
   "newest": "2026-11-15",
   "memory": {
    "on": null,
    "since": null,
    "sinceOffered": false,
    "priority": null,
    "waitsFor": null,
    "schedule": "",
    "lastRun": null,
    "canFeedNow": false,
    "canRemove": true
   },
   "backup": null,
   "scope": [],
   "behind": null,
   "connection": null,
   "upload": null,
   "notes": [
    "Merging into a source is not offered: moving episodes between namespaces would change what Suslik finds for each chat."
   ],
   "namespaces": [
    {
     "ns": "scratch",
     "episodes": 19,
     "examples": [
      "A test note",
      "Another"
     ],
     "detail": "last written 2026-10-01"
    },
    {
     "ns": "import_old",
     "episodes": 6,
     "examples": [
      "Old import"
     ],
     "detail": "last written 2026-03-01"
    }
   ],
   "actions": {
    "backup-now": null,
    "feed-now": null,
    "remove": null
   }
  }
 ],
 "updated": 1795686862,
 "generatedAt": "2026-11-26T09:54:23Z"
}
"""#
}

extension DemoBackend {
  func memorySourcesData(_ method: String, _ path: String, body: Data?) async throws -> Data {
    let health = try? GraphHealth.parse(try await sections.handle("GET", "api/v1/graphs/health", query: [], body: nil, demo: self))
    return try account.sources.handle(method, path, body: body, health: health, now: Date())
  }

  /// The demo graph's health with its catalog (every source the demo server has).
  func healthWithCatalog(_ data: Data) -> Data {
    guard var o = try? JSONSerialization.jsonObject(with: data) as? [String: Any], let health = try? GraphHealth.parse(data) else { return data }
    o["catalog"] = account.sources.catalog(health, now: Date())
    return (try? JSONSerialization.data(withJSONObject: o)) ?? data
  }

  /// For the captures: [id]'s [action] ("backup-now", "feed-now", "remove") shown in [state] ("queued", "running", "done",
  /// "failed").
  public func showSourceAction(_ id: String, _ action: String, _ state: String) {
    account.sources.show(id, action, state, now: Date().timeIntervalSince1970)
  }
}
