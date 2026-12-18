import Foundation

/// The demo's answers for the sections' routes, in the server's own JSON (so the app's parsing runs as it does against
/// the real gateway and Meeting Sync): an inbox, meetings with transcripts, people and voices, a small vault, skills.
public actor DemoSections {
  /// The Inbox item that asks him to approve the demo's add-on proposal.
  public static let proposalItem = "n_addon"
  private let now: Date
  private var inbox: [[String: Any]]
  private var dismissed: Set<String> = []
  private var named: [String: String] = [:]
  /// Voices told "not <name>": unnamed again.
  private var unnamed: Set<String> = []
  private var rejected: Set<String> = []
  private var renamed: [String: String] = [:]
  private var aliases: [String: [String]] = ["p_marcus": ["Mark"]]
  /// The Graphs section's answers and what was fixed through them. feature: graphs
  private var graphs: DemoGraphs

  public init(now: Date = Date()) {
    self.now = now
    graphs = DemoGraphs(now: now)
    let t = now.timeIntervalSince1970
    let today = DemoSections.day(now)
    inbox = [
      ["id": "n_standup", "title": "Coffee with Jan in 10 minutes", "body": "58 Mill Lane, Manchester. He wants to talk about **item 1**.",
       "kind": "meeting", "priority": "high", "target": "suslik://meeting/rec_coffee",
       "actions": [["id": "snooze", "label": "Remind in 10 min"], ["id": "late", "label": "Tell him I'm late"]], "createdAt": t - 540, "read": false],
      ["id": "n_brief", "title": "Your morning brief", "body": "- **3 meetings** today, the first at 11:00\n- Marcus is waiting for note 2\n- Rain after 16:00",
       "kind": "brief", "priority": "normal", "target": "suslik://note/Daily/\(today).md", "actions": [], "createdAt": t - 18_000, "read": false],
      ["id": "n_mail", "title": "3 emails need an answer", "body": "Jan asks about item 1; Person A wants a call next week; the letting agent needs a signed form.",
       "kind": "email", "priority": "normal", "actions": [["id": "draft", "label": "Draft Replies"], ["id": "later", "label": "Later"]],
       "createdAt": t - 7_200, "read": false],
      // An add-on the assistant made, waiting for his approval, as the server words it (its sheet: DemoConnectMore).
      ["id": DemoSections.proposalItem, "title": "Approve the Garmin week add-on?",
       "body": "The assistant made an add-on for you. Open it to see exactly what it reads, what it writes where, when it runs, what it can reach, and how its trial went.",
       "kind": "security", "priority": "normal", "target": "suslik://connector-proposal/p00000000000000a1", "actions": [], "createdAt": t - 10_800, "read": false],
      ["id": "n_birthday", "title": "Marcus's birthday is tomorrow", "body": "Last year you sent him a book.",
       "kind": "birthday", "priority": "normal", "target": "suslik://person/p_marcus", "actions": [], "createdAt": t - 90_000, "read": true],
      ["id": "n_backup", "title": "Nightly backup finished", "body": "142 MB · 3 new notes · 2 recordings", "kind": "backup", "priority": "normal",
       "actions": [], "createdAt": t - 180_000, "read": true],
    ]
  }

  static func day(_ d: Date) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    return f.string(from: d)
  }

  static func stamp(_ d: Date) -> String {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
    return f.string(from: d)
  }

  private func ago(days: Int, hour: Int, minute: Int = 0) -> Date {
    let cal = Calendar.current
    let d = cal.date(byAdding: .day, value: -days, to: now) ?? now
    return cal.date(bySettingHour: hour, minute: minute, second: 0, of: d) ?? d
  }

  // MARK: meetings

  struct Rec {
    var id: String, title: String?, filename: String, start: Date, duration: Double, place: (String, Double?, Double?)?, status = "done", stage: String? = nil
    var speakers: [Int: String]  // speaker → voice id
    var summary: String, points: [String], decisions: [String]
    var lines: [(Int, String)]
    /// Why it failed (status "failed"), as Meeting Sync says it.
    var reason: String? = nil
  }

  /// Recordings uploaded from this device in the demo, newest first: processing, as a new upload is.
  private var uploaded: [Rec] = []
  /// The demo's tus uploads by id (the file's SHA-256). feature: meetings.upload
  private var uploads: [String: (length: Int64, offset: Int64, name: String, recording: String?)] = [:]

  private var recs: [Rec] { uploaded + seeded.filter { showsFailed || $0.status != "failed" } }
  /// The captures' failed recording (`demoFailedRecording`): not in the demo otherwise.
  private var showsFailed = false

  private var seeded: [Rec] {
    [
      Rec(id: "rec_processing", title: nil, filename: "\(DemoSections.day(now)) 10-02.m4a", start: ago(days: 0, hour: 10, minute: 2), duration: 1260, place: nil,
          status: "processing", stage: "transcribing", speakers: [:], summary: "", points: [], decisions: [], lines: []),
      Rec(id: "rec_coffee", title: "Coffee with Jan", filename: "coffee.m4a", start: ago(days: 1, hour: 9, minute: 30), duration: 1_910,
          place: ("58 Mill Lane, Manchester", 53.47940, -2.24530), speakers: [0: "v_owner", 1: "v_jan"],
          summary: "Jan is in for item 1 if it starts before March; he wants to own part 2.",
          points: ["Jan joins if item 1 starts before March", "He wants to own part 2"], decisions: ["Jan reviews note 2"],
          lines: [(0, "Thanks for coming over. So, item 1: are you in?"), (1, "If it starts before March, yes. After that I've promised the semester."),
                  (0, "March works. Marcus wants option A."), (1, "Good. Then I'd like to own part 2: the checks, the reports."),
                  (0, "Deal. I'll send you the one-page plan tonight."), (1, "Send it to Marcus too, he'll have opinions about the order.")]),
      // One that failed, with Meeting Sync's reason (invented; only with demoFailedRecording).
      Rec(id: "rec_failed", title: nil, filename: "Call with Anna.m4a", start: ago(days: 1, hour: 17, minute: 40), duration: 95, place: nil,
          status: "failed", stage: "transcribing", speakers: [:], summary: "", points: [], decisions: [], lines: [],
          reason: "No speech was heard in this recording."),
      Rec(id: "rec_pitch", title: "Meeting 2", filename: "meeting-2.m4a", start: ago(days: 2, hour: 11), duration: 1_560,
          place: ("12 Quay Street, Manchester", 53.4801, -2.2530), speakers: [0: "v_owner", 1: "v_ravi", 2: "v_bea"],
          summary: "Ravi and Bea went through item 1 and want the numbers from the sample before the next step.",
          points: ["The numbers before the next step", "Ravi can bring two more people"], decisions: ["Follow up with note 2 in two weeks"],
          lines: [(1, "Walk us through item 1. Who is it for?"), (0, "Everyone on the list, in two groups."),
                  (2, "And how fast can you show the numbers?"), (0, "One sample in two weeks, with every result counted."),
                  (1, "We'd want those numbers before the next step. I can bring two more people."), (0, "That would be great. I'll send the plan.")]),
      Rec(id: "rec_kickoff", title: "Kick-off meeting", filename: "kickoff.m4a", start: ago(days: 5, hour: 15), duration: 2_820,
          place: ("Zoom", nil, nil), speakers: [0: "v_owner", 1: "v_marcus", 2: "v_jan"],
          summary: "Meeting 1: who is in, item 1, and the dates.",
          points: ["Point 1", "Point 2"],
          decisions: ["Decision 1", "Alex drafts a one-page plan"],
          lines: [(0, "Let's start with who is in. Marcus, you're leading part 1?"), (1, "Yes. And I'd do it with option A, not option B."),
                  (2, "Agreed on option A. Do we have a start date?"), (0, "The first week of next month. Everything is ready by then."),
                  (1, "Then we pick the items we use most and start with them."), (2, "And count every result. That's the visible part."),
                  (0, "Dates: a sample first, then the full plan."), (1, "I'll write list 1 by Monday."),
                  (0, "And I'll draft a one-page plan.")]),
      Rec(id: "rec_bank", title: "Flat lease and deposit", filename: "lease.m4a", start: ago(days: 8, hour: 10), duration: 2_400,
          place: ("Riverside Lettings, 2 Market Street, Manchester", 53.48230, -2.24100), speakers: [0: "v_owner", 1: "v_anna"],
          summary: "Renewing the flat lease: the agent needs the signed form and the deposit receipt; the new lease starts in about four weeks.",
          points: ["Signed form and deposit receipt", "New lease: in about four weeks"], decisions: ["Anna sends the deposit receipt"],
          lines: [(1, "We need the signed form and the deposit receipt."), (0, "I'll bring both on Thursday."), (1, "Then the new lease starts in about four weeks.")]),
      Rec(id: "rec_hiring", title: "Meeting 3", filename: "interview.m4a", start: ago(days: 12, hour: 14), duration: 3_300,
          place: ("58 Mill Lane, Manchester", 53.47943, -2.24527), speakers: [0: "v_owner", 1: "v_x"],
          summary: "Strong background, wants to work from Prague; asked about item 1.",
          points: ["Strong background", "Remote from Prague"], decisions: ["Second interview with Marcus"],
          lines: [(0, "Tell me about the last project you were proud of."), (1, "Item 3, last year, in Prague."), (0, "Would you share the results?"), (1, "I'd insist on it.")]),
      Rec(id: "rec_design", title: "Meeting 4", filename: "design.m4a", start: ago(days: 20, hour: 16), duration: 1_500,
          place: ("24 Harbour Lane, Manchester", 53.47512, -2.25661), speakers: [0: "v_owner", 1: "v_anna"],
          summary: "Page 1 should lead with the results, not the method.", points: ["Lead with the results"], decisions: ["One page, no jargon"],
          lines: [(1, "Lead with the results, not with the method."), (0, "One page, no jargon. Agreed.")]),
    ]
  }

  /// What Match Speakers finds for an unnamed voice that has no guess yet (invented).
  static var guesses: [String: [String: Any]] {
    ["v_x": ["name": "Person C", "confidence": 0.74, "evidence": "Introduced as Person C at 00:04"]]
  }
  /// The recordings Match Speakers was asked for.
  private var matched: Set<String> = []
  /// Samples told "not them", split off or moved (a person page's voice): gone from their voice.
  /// Backs the screen feature people.voices.samples.
  private var droppedSamples: Set<String> = []
  private var splitCount = 0
  /// The demo's voices, as GET /v1/voices lists them.
  static let voiceIds = ["v_owner", "v_marcus", "v_anna", "v_ravi", "v_bea", "v_jan", "v_x"]

  static let voiceNames: [String: String] = [
    "v_marcus": "Marcus Fairweather", "v_anna": "Anna Kovacs", "v_ravi": "Person A", "v_bea": "Person B",
  ]

  private func voiceName(_ v: String) -> String? { unnamed.contains(v) ? nil : named[v] ?? DemoSections.voiceNames[v] }

  private func label(_ voice: String, _ speaker: Int) -> String {
    if voice == "v_owner" { return "Alex" }
    return voiceName(voice) ?? "Speaker \(speaker + 1)"
  }

  /// The picture each demo meeting's summary chose (Meeting Sync's `emoji`); one still processing has none yet.
  static let emoji: [String: String] = ["rec_coffee": "☕", "rec_pitch": "🚀", "rec_kickoff": "🗓️", "rec_bank": "🗂️", "rec_hiring": "🧑‍💼",
                                        "rec_design": "🎨"]

  private func recordingRow(_ r: Rec) -> [String: Any] {
    var o: [String: Any] = ["id": r.id, "filename": r.filename, "status": r.status, "meeting_start": DemoSections.stamp(r.start), "duration_s": r.duration]
    if r.status == "done", let e = DemoSections.emoji[r.id] { o["emoji"] = e }
    if let title = r.title { o["title"] = title }
    if let s = r.stage { o["stage"] = s }
    o["reason"] = r.reason ?? NSNull()
    if let p = r.place {
      var place: [String: Any] = ["label": p.0]
      if let lat = p.1, let lng = p.2 { place["lat"] = lat; place["lng"] = lng }
      o["place"] = place
    }
    if r.status == "done" {
      o["participants"] = r.speakers.sorted { $0.key < $1.key }.map { n, v in
        ["speaker": n, "label": label(v, n), "person": v == "v_owner" ? "owner" : v, "named": voiceName(v) != nil || v == "v_owner", "owner": v == "v_owner"] as [String: Any]
      }
    }
    return o
  }

  private func detail(_ r: Rec) -> [String: Any] {
    var o = recordingRow(r)
    o["summary"] = ["title": r.title ?? "", "description": r.summary, "key_points": r.points, "decisions": r.decisions,
                    "action_items": r.id == "rec_kickoff" ? [["task": "Item 1", "owner": "Alex", "due": "Fri"],
                                                             ["task": "Item 2", "owner": "Marcus", "due": "Mon"]] : []]
    var at = 4.0
    var turns: [[String: Any]] = []
    for (s, text) in r.lines {
      let len = Double(text.count) / 14 + 2
      turns.append(["speaker": s, "start": at, "end": at + len, "text": text])
      at += len + 1.5
    }
    o["turns"] = turns
    o["speakers"] = r.speakers.sorted { $0.key < $1.key }.map { n, v -> [String: Any] in
      let owner = v == "v_owner"
      let isNamed = owner || voiceName(v) != nil
      var s: [String: Any] = ["speaker": n, "label": owner ? "Alex" : label(v, n), "person": owner ? "owner" : v, "voice": v, "named": isNamed, "owner": owner]
      if !isNamed, v == "v_jan" {
        s["guess"] = ["name": "Jan Novak", "confidence": 0.82, "evidence": "Addressed as Jan at 00:21", "person_id": "p_jan"]
      }
      // Asked to match again (Match Speakers): the transcript's guess for one that had none.
      if !isNamed, matched.contains(r.id), s["guess"] == nil, let g = DemoSections.guesses[v] { s["guess"] = g }
      return s
    }
    o["audio"] = "/v1/recordings/\(r.id)/audio"
    o["matching"] = false
    return o
  }

  // MARK: people

  private var voiceList: [[String: Any]] {
    let recs = recs.filter { $0.status == "done" }
    var out: [[String: Any]] = []
    for v in ["v_owner", "v_marcus", "v_anna", "v_ravi", "v_bea", "v_jan", "v_x"] {
      let mine = recs.filter { $0.speakers.values.contains(v) }
      var o: [String: Any] = ["id": v, "owner": v == "v_owner", "label": v == "v_jan" ? "Voice 7" : v == "v_x" ? "Voice 9" : "Voice",
                              "meetings": v == "v_bea" ? 4 : mine.count, "seconds": 300.0 * Double(mine.count)]
      if let last = mine.map(\.start).max() { o["last_seen"] = DemoSections.stamp(last) }
      if v == "v_owner" { o["name"] = "Alex" } else if let n = voiceName(v) { o["name"] = n }
      if v == "v_jan", voiceName(v) == nil {
        o["suggestions"] = [["name": "Jan Novak", "person_id": "p_jan", "person_name": "Jan Novak", "voice": 0.78, "confidence": "high",
                             "evidence": ["Addressed as Jan in 2 meetings"]]]
      }
      out.append(o)
    }
    return out
  }

  /// What a voice is built from (GET /v1/voices/<id> → samples): its speakers in the meetings, and for Marcus two
  /// Telegram voice notes (invented). feature: people.voices.samples
  private func samples(_ v: String) -> [[String: Any]] {
    var out: [[String: Any]] = []
    for r in recs where r.status == "done" {
      for (n, voice) in r.speakers.sorted(by: { $0.key < $1.key }) where voice == v {
        let said = r.lines.filter { $0.0 == n }.reduce(0.0) { $0 + Double($1.1.count) / 14 + 2 }
        let score: Any = out.isEmpty ? (NSNull() as Any) : (0.84 as Any)
        out.append(["source": "meeting:\(r.id):\(n)", "kind": "meeting", "job": r.id, "speaker": n, "title": r.title ?? "",
                    "date": DemoSections.stamp(r.start), "seconds": (said * 10).rounded() / 10, "in_voiceprint": true, "confirmed": out.isEmpty,
                    "score": score])
      }
    }
    if v == "v_marcus" {
      for (i, file) in ["marcus-1.ogg", "marcus-2.ogg"].enumerated() {
        out.append(["source": "telegram:\(file)", "kind": "voice note", "title": file, "seconds": 9.0 + Double(i) * 5, "in_voiceprint": true,
                    "confirmed": false, "score": NSNull()])
      }
    }
    return out.filter { !droppedSamples.contains($0["source"] as? String ?? "") }
  }

  /// The voices that sound like `v` (GET /v1/voices/<id> → similar; invented scores).
  private func similar(_ v: String) -> [[String: Any]] {
    let alike: [(String, Double)] = [("v_x", 0.41), ("v_ravi", 0.36), ("v_bea", 0.33)]
    return alike.filter { $0.0 != v }.prefix(2).map { o, score -> [String: Any] in
      ["id": o, "label": voiceName(o) ?? (o == "v_x" ? "Voice 9" : "Voice"), "score": score, "named": voiceName(o) != nil]
    }
  }

  private func card(_ id: String) -> [String: Any]? {
    // The registry ids of the people with a meeting voice (the Graphs section links to people by these).
    let voice = ["p_marcus": "v_marcus", "p_jan": "v_jan", "p_anna": "v_anna", "p_ravi": "v_ravi", "p_bea": "v_bea"][id] ?? id
    guard let name = renamed[id] ?? voiceName(voice) ?? (id == "p_jan" ? "Jan Novak" : nil) else { return nil }
    let registry = id.hasPrefix("p_") ? id : voice == "v_marcus" ? "p_marcus" : voice
    return ["id": registry, "name": renamed[registry] ?? name, "aliases": aliases[registry] ?? [], "voices": [["id": voice, "label": name, "named": true]],
            "recordings": recs.filter { $0.speakers.values.contains(voice) }.map(recordingRow)]
  }

  private func dossier(_ pid: String) -> [String: Any] {
    guard pid == "p_marcus" || pid == "v_marcus" else {
      return ["pid": pid, "name": card(pid)?["name"] ?? pid, "status": "empty", "contacts": [], "counts": [:], "sources": []]
    }
    func keep(_ items: [[String: Any]]) -> [[String: Any]] { items.filter { !rejected.contains($0["text"] as? String ?? "") } }
    return [
      "pid": pid, "name": renamed["p_marcus"] ?? "Marcus Fairweather", "status": "ready", "updatedAt": now.timeIntervalSince1970 - 7_200,
      "contacts": [["kind": "email", "value": "marcus@example.com"], ["kind": "phone", "value": "+44 7700 900123", "label": "WhatsApp"],
                   ["kind": "telegram", "value": "@mfairweather", "label": "Telegram"]],
      "counts": ["meetings": 2, "notes": 2, "chats": 1, "emails": 4],
      "dossier": [
        "summary": "Marcus Fairweather: two meetings, two notes and one chat with you.",
        "facts": keep([["text": "Fact 1 from note 1", "sources": ["S1"]],
                       ["text": "Fact 2 from meeting 1", "sources": ["S2"]],
                       ["text": "Lives in Manchester, near the canal", "sources": ["S3"]]]),
        "topics": keep([["text": "Topic 1", "sources": ["S2"]], ["text": "Topic 2", "sources": ["S2"]]]),
        "threads": keep([["text": "Send him note 2", "sources": ["S2"], "who": "you"],
                         ["text": "He shares list 1", "sources": ["S2"], "who": "them"]]),
        "lastContact": ["date": DemoSections.day(ago(days: 5, hour: 15)), "kind": "meeting", "about": "Kick-off call"],
        "sourceCount": 12,
      ],
      "sources": [["id": "S1", "kind": "note", "title": "People/Marcus Fairweather", "ref": ["note": "People/Marcus Fairweather.md"]],
                  ["id": "S2", "kind": "meeting", "title": "Kick-off meeting", "date": DemoSections.day(ago(days: 5, hour: 15)), "ref": ["meeting": "rec_kickoff"]],
                  ["id": "S3", "kind": "email", "title": "Re: item 1", "date": DemoSections.day(ago(days: 3, hour: 9))]],
    ]
  }

  // MARK: notes

  private var vault: [String: (markdown: String, mtime: Double, person: String?, meeting: String?)] {
    let t = now.timeIntervalSince1970
    let today = DemoSections.day(now)
    return [
      "Daily/\(today).md": ("""
        # \(now.formatted(.dateTime.weekday(.wide).month(.wide).day()))

        - Coffee with [[Jan Novak|Jan]] at 9:30: he is in if we start before March
        - Send [[Marcus Fairweather]] the [[Notes on item 2]]
        - Call the agent about the signed form
        - [ ] Book the room for the design review
        - [x] Reply to Person A

        Rain after 16:00: take the umbrella.
        """, t - 3_600, nil, nil),
      "Daily/\(DemoSections.day(ago(days: 1, hour: 9))).md": ("# Yesterday\n\n- Notes for [[Notes on item 1]]\n", t - 90_000, nil, nil),
      "People/Marcus Fairweather.md": ("""
        # Marcus Fairweather

        Works on [[Notes on item 1]].

        ## Notes
        - Prefers **option A**
        - Met at the [[Kick-off meeting]] call
        - Birthday: March 3

        > [!tip] Ask him
        > Which item comes first?
        """, t - 200_000, "p_marcus", nil),
      "People/Jan Novak.md": ("# Jan Novak\n\nWants to own part 2. See [[Notes on item 1]].\n", t - 95_000, nil, nil),
      "Projects/Notes on item 1.md": ("""
        # Notes on item 1

        A sample note: a list of items, who works on them, and what comes next.

        ## Team
        - [[Marcus Fairweather]]: part 1
        - [[Jan Novak|Jan]]: part 2
        - Tobias: thinking about it

        ## Next
        1. The [[Notes on item 2]]
        2. The numbers from the sample ([[Notes on item 3]])

        ```python
        def scale(values: list[float], factor: float) -> list[float]
        ```
        """, t - 50_000, nil, nil),
      "Projects/Notes on item 2.md": ("# Notes on item 2\n\n1. Pick the items we use most\n2. Try each one on a sample\n3. Publish what worked and what did not\n\n| Item | Owner | State |\n|---|---|---|\n| Part 1 | [[Marcus Fairweather]] | **Done** |\n| Part 2 | [[Jan Novak]] | In progress |\n| Part 3 | Tobias | Not started |\n\nOwner: [[Marcus Fairweather]].\n", t - 30_000, nil, nil),
      "Real Meetings/\(DemoSections.day(ago(days: 5, hour: 15)))/15-00 Kick-off meeting.md": ("""
        # Kick-off meeting

        ![[kickoff.m4a]]

        With [[Marcus Fairweather]] and Jan. Decisions: **decision 1**; Alex drafts the [[Notes on item 2]].
        """, t - 430_000, nil, "rec_kickoff"),
    ]
  }

  private func row(_ path: String) -> [String: Any] {
    let n = vault[path]!
    let dir = path.contains("/") ? String(path[..<path.lastIndex(of: "/")!]) : ""
    var o: [String: Any] = ["path": path, "title": NoteRow.fileTitle(path), "dir": dir, "mtime": n.mtime]
    if let h = n.markdown.components(separatedBy: "\n").first(where: { $0.hasPrefix("# ") }) { o["title"] = String(h.dropFirst(2)) }
    if let p = n.person { o["personId"] = p }
    if let m = n.meeting { o["meetingId"] = m }
    if dir == "Daily" { o["date"] = NoteRow.fileTitle(path) }
    return o
  }

  /// Every [[wiki-link]] of [markdown] → the vault note it names, or null.
  private func vaultLinks(_ markdown: String) -> [String: Any] {
    var links: [String: Any] = [:]
    for t in targets(markdown) { links[t] = resolve(t) ?? NSNull() }
    return links
  }

  private func resolve(_ target: String) -> String? {
    vault.keys.filter { NoteRow.fileTitle($0).caseInsensitiveCompare(target) == .orderedSame }.min { $0.count < $1.count }
  }

  private func targets(_ markdown: String) -> [String] {
    let ns = markdown as NSString
    return NoteMarkdown.wiki.matches(in: markdown, range: NSRange(location: 0, length: ns.length)).compactMap { m in
      ns.substring(with: m.range(at: 1)) == "!" ? nil : ns.substring(with: m.range(at: 2)).trimmingCharacters(in: .whitespaces)
    }
  }

  private func backlinks(_ path: String) -> [[String: Any]] {
    let name = NoteRow.fileTitle(path)
    return vault.filter { k, v in k != path && targets(v.markdown).contains { $0.caseInsensitiveCompare(name) == .orderedSame } }
      .sorted { $0.value.mtime > $1.value.mtime }.map { row($0.key) }
  }

  // MARK: skills

  private func skill(_ name: String, at: Double?) -> [String: Any]? {
    let t = now.timeIntervalSince1970 * 1000
    switch name {
    case "gmail-bulk-triage":
      return ["name": name, "title": name, "description": "Sort a full inbox: archive the noise, keep what needs him.",
              "markdown": """
                # Gmail bulk triage

                Use when the owner asks to clean up his mail, or more than 30 emails piled up.

                ## Archive
                - Newsletters, promos and notifications
                - Substack newsletters, unless he replied to the author
                - Shipping updates once delivered

                ## Keep
                - Anything from a person he has met (People)
                - Security alerts

                ## Ask
                Show a checklist card with everything ticked to archive; he unticks what to keep.
                """,
              "archived": false, "updatedAt": at ?? t - 250_000_000, "versions": 4,
              "change": ["at": at ?? t - 250_000_000, "created": false, "archived": false, "added": 2, "removed": 1,
                         "diff": [["op": "…", "skipped": 3], ["op": " ", "text": "## Archive"], ["op": " ", "text": "- Newsletters, promos and notifications"],
                                  ["op": "-", "text": "- Shipping updates"], ["op": "+", "text": "- Substack newsletters, unless he replied to the author"],
                                  ["op": "+", "text": "- Shipping updates once delivered"], ["op": " ", "text": ""], ["op": " ", "text": "## Keep"],
                                  ["op": "…", "skipped": 6]]]]
    case "community-people-scouting":
      return ["name": name, "title": name, "description": "Find people **worth** meeting in a community.",
              "markdown": "# Community people scouting\n\nRead the community's channels; list people worth meeting with one line on why.\n",
              "archived": false, "updatedAt": t - 900_000_000, "versions": 1,
              "change": ["at": t - 900_000_000, "created": true, "archived": false, "added": 3, "removed": 0, "diff": []]]
    default: return nil
    }
  }

  // MARK: voice naming (feature: meetings.voice_naming_progress)

  /// How the demo's naming tasks move: in real time (about 8 s), held at a moment of their run, or over at once
  /// (screenshots and tests).
  public enum NamingClock: Sendable { case live, frozen(Double), done }

  struct DemoTask {
    enum Change { case name(String, String), not(String), none }
    var id: String
    var kind: String
    var voice: String
    var name: String?
    var asked: [String: Any]
    var speaker: Int?
    var started: Date
    /// Seconds into its run at which it fails (the demo of an error).
    var failAt: Double?
    /// 1 for a naming; a similar voice's answer runs faster.
    var scale: Double
    var change: Change
    var applied = false
    var meetings: Int
  }

  private var tasks: [DemoTask] = []
  private var namingClock: NamingClock = .live
  private var failNext = false
  private var taskCount = 0
  /// Where each step ends (seconds into the run), and its total.
  static let stepEnds: [Double] = [0.8, 2.0, 6.0, 8.0]

  func setShowsFailed(_ on: Bool) { showsFailed = on }

  func setNaming(_ clock: NamingClock, failNext: Bool) {
    namingClock = clock
    self.failNext = failNext
  }

  private func begin(kind: String, voice: String, name: String?, change: DemoTask.Change, asked: [String: Any], speaker: Int?) -> [String: Any] {
    taskCount += 1
    var a = asked
    a["at"] = Int(Date().timeIntervalSince1970)
    let meetings = max(1, recs.filter { $0.status == "done" && $0.speakers.values.contains(voice) }.count)
    let t = DemoTask(id: "vt-demo\(taskCount)", kind: kind, voice: voice, name: name, asked: a, speaker: speaker, started: Date(),
                     failAt: failNext ? 3.0 : nil, scale: kind == "name" ? 1 : 0.2, change: change, meetings: meetings)
    failNext = false
    tasks.append(t)
    settleTasks()
    return view(tasks.last!)
  }

  static func orNull(_ s: String?) -> Any { s.map { $0 as Any } ?? NSNull() }

  private func elapsed(_ t: DemoTask) -> Double {
    switch namingClock {
    case .live: return Date().timeIntervalSince(t.started) / t.scale
    case .frozen(let at): return at
    case .done: return 1e6
    }
  }

  /// A finished task's change, made once (Meeting Sync saves at once; the demo when the steps are over).
  private func settleTasks() {
    for i in tasks.indices where !tasks[i].applied {
      let e = elapsed(tasks[i])
      guard e >= DemoSections.stepEnds.last!, tasks[i].failAt.map({ e < $0 }) ?? true else { continue }
      tasks[i].applied = true
      switch tasks[i].change {
      case .name(let v, let n): if n != "me" { named[v] = n; unnamed.remove(v) }
      case .not(let v): named[v] = nil; unnamed.insert(v)
      case .none: break
      }
    }
  }

  private func view(_ t: DemoTask) -> [String: Any] {
    let fail = t.failAt.map { elapsed(t) >= $0 } ?? false
    let e = fail ? t.failAt! : elapsed(t)
    let totals = [0, 6, 297, t.meetings]
    var steps: [[String: Any]] = []
    var start = 0.0
    for (i, key) in VoiceTask.stepKeys.enumerated() {
      let end = DemoSections.stepEnds[i]
      let (state, done): (String, Int) = e >= end ? ("done", totals[i])
        : e >= start ? (fail ? "failed" : "running", Int(Double(totals[i]) * (e - start) / (end - start))) : ("pending", 0)
      steps.append(["key": key, "state": state, "done": done, "total": e >= start ? totals[i] : 0])
      start = end
    }
    var matches: [[String: Any]] = []
    if t.kind == "name" {
      if e >= 2.3 { matches.append(["id": "v_anon_31", "label": "Voice 31", "named": false, "owner": false, "score": NSNull(), "state": "merged",
                                    "meetings": NSNull(), "recordings": [] as [Any]]) }
      if e >= 3.0 { matches.append(["id": "v_anon_12", "label": "Voice 12", "named": false, "owner": false, "score": 0.62, "state": "suggested", "meetings": 2,
                                    "recordings": [["id": "rec_pitch", "title": "Meeting 2", "date": DemoSections.stamp(ago(days: 2, hour: 11))]]]) }
      if e >= 4.6 { matches.append(["id": "v_anon_18", "label": "Voice 18", "named": false, "owner": false, "score": 0.47, "state": "suggested", "meetings": 1,
                                    "recordings": [["id": "rec_design", "title": "Meeting 4", "date": DemoSections.stamp(ago(days: 20, hour: 16))]]]) }
    }
    let over = !fail && e >= DemoSections.stepEnds.last!
    var result: Any = NSNull()
    if over {
      let n = voiceName(t.voice)
      let shown = DemoSections.orNull(t.name == "me" ? "Alex" : n)
      switch t.kind {
      case "name" where t.speaker != nil: result = ["speaker": t.speaker!, "person": t.voice, "name": shown, "relabelled": t.meetings] as [String: Any]
      case "name": result = ["person": t.voice, "name": shown, "meetings": t.meetings, "merged_into": NSNull(), "relabelled": t.meetings] as [String: Any]
      default: result = ["person": t.voice, "name": shown, "meetings": t.meetings, "relabelled": t.meetings] as [String: Any]
      }
    }
    let now = t.started.timeIntervalSince1970
    return ["id": t.id, "kind": t.kind, "voice": t.voice, "name": DemoSections.orNull(t.name), "status": fail ? "failed" : over ? "done" : "running",
            "error": DemoSections.orNull(fail ? "The voice bank is busy with another change. Try again in a minute." : nil), "steps": steps, "matches": matches,
            "result": result, "asked": t.asked, "started_at": now, "updated_at": now + min(e, 8) * t.scale, "version": Int(e * 10)]
  }

  // MARK: routing

  func handle(_ method: String, _ path: String, query: [URLQueryItem], body: Data?, demo: DemoBackend) async throws -> Data {
    if path == "api/v1/mentions", method == "GET" { return try await demo.mentionsData(query: query) }
    if path == "api/v1/find" || path.hasPrefix("api/v1/find/") {
      return try await demo.findData(method, path.split(separator: "/").dropFirst(2).map(String.init), query: query, body: body)
    }
    if method == "GET", path == "api/v1/notes/workspace/file" {
      let raw = query.first { $0.name == "path" }?.value ?? ""
      let p = DemoWorkspace.normalise(raw).path
      guard let d = DemoWorkspace.docs(now: now.timeIntervalSince1970)[p] else { throw DemoWorkspace.gone(p) }
      return d.body
    }
    let answer = try await route(method, path, query: query, body: body, demo: demo)
    return try JSONSerialization.data(withJSONObject: answer, options: [.fragmentsAllowed])
  }

  private func route(_ method: String, _ path: String, query: [URLQueryItem], body: Data?, demo: DemoBackend) async throws -> Any {
    func q(_ k: String) -> String? { query.first { $0.name == k }?.value }
    let b = J(body.flatMap { try? JSONSerialization.jsonObject(with: $0) })
    let parts = path.split(separator: "/").map { String($0).removingPercentEncoding ?? String($0) }
    guard parts.count >= 3, parts[0] == "api", parts[1] == "v1" else { throw GatewayError(status: 404, message: "not found") }
    let p = Array(parts.dropFirst(2))
    func notFound() -> GatewayError { GatewayError(status: 404, message: "not found") }

    switch (method, p.first ?? "") {
    case ("GET", "inbox") where p.count == 1:
      let items = inbox.filter { !dismissed.contains($0["id"] as! String) }
      return ["items": items, "unread": items.filter { !($0["read"] as! Bool) }.count]
    case (_, "inbox"):
      guard p.count >= 2, let i = inbox.firstIndex(where: { $0["id"] as? String == p[1] }) else { throw notFound() }
      if p.count == 2 { return inbox[i] }
      switch p[2] {
      case "read": inbox[i]["read"] = true; return inbox[i]
      case "dismiss": inbox[i]["read"] = true; dismissed.insert(p[1]); return [String: Any]()
      case "open", "reply", "action":
        inbox[i]["read"] = true
        if p[2] == "open", let target = inbox[i]["target"] as? String { return ["target": target] }
        var chatId = inbox[i]["chatId"] as? Int64
        if chatId == nil {
          let title = inbox[i]["title"] as! String, text = inbox[i]["body"] as? String ?? ""
          chatId = await demo.seed(title: title, text: "**\(title)**" + (text.isEmpty ? "" : "\n\n\(text)")).id
          inbox[i]["chatId"] = chatId
        }
        if p[2] == "open" { return ["chatId": chatId!] }
        var text = b["text"].string
        if p[2] == "action" {
          let actions = inbox[i]["actions"] as? [[String: String]] ?? []
          guard let a = actions.first(where: { $0["id"] == b["actionId"].string }) else { throw GatewayError(status: 400, message: "unknown action") }
          text = "[action: \(a["label"] ?? "")]"
        }
        let m = try await demo.send(chatId: chatId!, clientId: "inbox-\(UUID().uuidString)", text: text, fileIds: [], replyTo: nil, prompt: nil)
        return try JSONSerialization.jsonObject(with: try JSONEncoder().encode(m))
      default: throw notFound()
      }

    case ("GET", "search"):
      let msgs = await demo.search(q("q") ?? "", limit: Int(q("limit") ?? "") ?? 50)
      return ["messages": try JSONSerialization.jsonObject(with: try JSONEncoder().encode(msgs))]

    case ("POST", "discussions"):
      let ids = b["recordingIds"].strings
      let titles = ids.compactMap { id in recs.first { $0.id == id }?.title }
      let c = await demo.seed(title: titles.count == 1 ? titles[0] : EnglishCount.of(ids.count, "meeting"),
                              text: "I have read \(titles.map { "**\($0)**" }.joined(separator: ", ")). What would you like to know?", meetingIds: ids)
      return try JSONSerialization.jsonObject(with: try JSONEncoder().encode(c))

    case ("GET", "skills"):
      guard p.count == 2, let s = skill(p[1], at: q("at").flatMap(Double.init)) else { throw notFound() }
      return s

    case (_, "people") where p.count >= 3 && p[2] == "dossier":
      if p.count == 4, p[3] == "reject" { rejected.insert(b["text"].string); return ["ok": true] }
      if p.count == 4, p[3] == "exclude" { return ["ok": true] }
      return dossier(p[1])

    case ("GET", "notes"):
      if p.count == 1 {
        let dir = q("dir") ?? ""
        let prefix = dir.isEmpty ? "" : dir + "/"
        var folders: [String: Int] = [:]
        var notes: [[String: Any]] = []
        for k in vault.keys where k.hasPrefix(prefix) {
          let rest = k.dropFirst(prefix.count)
          if let slash = rest.firstIndex(of: "/") { folders[String(rest[..<slash]), default: 0] += 1 } else { notes.append(row(k)) }
        }
        return ["dir": dir, "folders": folders.keys.sorted().map { ["name": $0, "path": prefix + $0, "count": folders[$0]!] },
                "notes": notes.sorted { ($0["mtime"] as! Double) > ($1["mtime"] as! Double) }]
      }
      switch p[1] {
      case "workspace":
        let (_, path) = DemoWorkspace.normalise(q("path") ?? "")
        guard !path.isEmpty else { throw DemoWorkspace.badPath() }
        guard let d = DemoWorkspace.docs(now: now.timeIntervalSince1970)[path] else { throw DemoWorkspace.gone(path) }
        return DemoWorkspace.json(path, d, vaultLinks: vaultLinks)
      case "note":
        // A path the bot got wrong ("../../../home/node/.openclaw/workspace/x.md", "/home/...") is read as the server
        // reads it: a workspace document, a vault note, or refused.
        let raw = q("path") ?? ""
        if raw.hasPrefix("/") || raw.split(separator: "/").contains(where: { $0 == ".." || $0 == "." }) || raw.contains(".openclaw/workspace/") {
          let (inWorkspace, p) = DemoWorkspace.normalise(raw)
          if inWorkspace {
            guard let d = DemoWorkspace.docs(now: now.timeIntervalSince1970)[p] else { throw DemoWorkspace.gone(p) }
            return DemoWorkspace.json(p, d, vaultLinks: vaultLinks)
          }
          guard vault[p] != nil else { throw DemoWorkspace.badPath() }
          return try await route(method, path, query: [URLQueryItem(name: "path", value: p)], body: body, demo: demo)
        }
        guard let path = q("path"), let n = vault[path] else { throw GatewayError(status: 404, message: "no such note") }
        var o = row(path)
        o["source"] = "vault"
        o["markdown"] = n.markdown
        var links: [String: Any] = [:]
        for t in targets(n.markdown) { links[t] = resolve(t) ?? NSNull() }
        o["links"] = links
        o["backlinks"] = backlinks(path)
        return o
      case "search":
        let term = (q("q") ?? "").lowercased()
        return ["notes": vault.filter { $0.key.lowercased().contains(term) || $0.value.markdown.lowercased().contains(term) }
          .sorted { $0.value.mtime > $1.value.mtime }.map { k, v -> [String: Any] in
            var o = row(k)
            if let line = v.markdown.components(separatedBy: "\n").first(where: { $0.lowercased().contains(term) }) {
              o["snippet"] = line.replacingOccurrences(of: term, with: "«\(term)»", options: .caseInsensitive)
            }
            return o
          }]
      case "daily":
        let path = "Daily/\(q("date") ?? DemoSections.day(now)).md"
        return ["note": vault[path] == nil ? NSNull() as Any : row(path) as Any]
      case "meeting":
        return ["notes": vault.filter { $0.value.meeting == p.last }.map { row($0.key) }]
      case "person":
        let own = vault.first { $0.value.person == p[2] || NoteRow.fileTitle($0.key) == q("name") }?.key
        return ["note": own.map(row) as Any? ?? NSNull(), "mentions": own.map(backlinks) ?? []]
      default: throw notFound()
      }

    case (_, "meetings"):
      return try meetingSync(method, Array(p.dropFirst()), q: q, body: b)

    case ("GET", "graphs"):
      return try graphs.route(p, q: q, off: await demo.graphSourcesOff())

    // A fact answered from the review of dates: gone from the issues.
    case ("POST", "graphs") where p.count == 4 && p[1] == "facts" && ["date", "remove", "fine"].contains(p[3]):
      graphs.factsDone.insert(p[2])
      return ["ok": true, "uuid": p[2], "action": p[3]]

    case ("PUT", "graphs") where p.count == 4 && p[1] == "circles" && p[3] == "name":
      return try graphs.renameCircle(p[2], name: b["name"].str)

    default:
      throw notFound()
    }
  }

  private func meetingSync(_ method: String, _ p: [String], q: (String) -> String?, body: J) throws -> Any {
    guard p.first == "v1", p.count >= 2 else { throw GatewayError(status: 404, message: "not found") }
    let rest = Array(p.dropFirst())
    settleTasks()
    let async = q("async") == "true"
    switch (method, rest[0]) {
    case ("GET", "voices") where rest.count >= 2 && rest[1] == "tasks":
      if rest.count == 2 { return ["tasks": tasks.reversed().map(view)] }
      guard let t = tasks.first(where: { $0.id == rest[2] }) else { throw GatewayError(status: 404, message: "no such task") }
      return view(t)
    case ("POST", "recordings") where async && rest.count == 5 && rest[2] == "speakers" && (rest[4] == "name" || rest[4] == "not"):
      guard let r = recs.first(where: { $0.id == rest[1] }), let n = Int(rest[3]), let v = r.speakers[n] else {
        throw GatewayError(status: 404, message: "not found")
      }
      let name = body["name"].string
      // An empty name: Someone Else / Unknown, the speaker unnamed again (feature: meetings.speaker_change).
      if rest[4] == "name" { guard name.count <= 80 else { throw GatewayError(status: 400, message: "name too long") } }
      return begin(kind: rest[4], voice: v, name: rest[4] == "name" ? name : nil, change: rest[4] == "name" && !name.isEmpty ? .name(v, name) : .not(v),
                   asked: ["action": rest[4], "recording": r.id, "speaker": n, "voice": NSNull(),
                           "person": DemoSections.orNull(body["person_id"].str ?? body["person"].str), "name": DemoSections.orNull(rest[4] == "name" ? name : nil)],
                   speaker: n)
    case ("POST", "voices") where async && rest.count == 3 && ["name", "not", "merge"].contains(rest[2]):
      let v = rest[1], name = body["name"].string
      // A voice told it is not someone (Not Them, Not the Same As…) keeps its own name, as Meeting Sync's does.
      let change: DemoTask.Change = rest[2] == "name" ? .name(v, name) : .none
      // A merge ends as the voice joined into (Meeting Sync's task follows it there).
      let subject = rest[2] == "merge" ? body["into"].str ?? v : v
      return begin(kind: rest[2], voice: subject, name: rest[2] == "name" ? name : nil, change: change,
                   asked: ["action": rest[2], "recording": NSNull(), "speaker": NSNull(), "voice": v,
                           "person": DemoSections.orNull(body["person_id"].str ?? body["person"].str ?? body["into"].str),
                           "name": DemoSections.orNull(rest[2] == "name" ? name : nil)],
                   speaker: nil)
    // Backs the screen feature people.voices.sample_not.
    case ("POST", "voices") where rest.count == 5 && rest[2] == "samples" && rest[4] == "not":
      let v = rest[1], source = rest[3]
      guard samples(v).contains(where: { $0["source"] as? String == source }) else { throw GatewayError(status: 404, message: "unknown voice or sample") }
      droppedSamples.insert(source)
      return begin(kind: "not", voice: v, name: nil, change: .none,
                   asked: ["action": "not", "recording": NSNull(), "speaker": NSNull(), "voice": v, "person": v, "name": NSNull()], speaker: nil)
    // Backs the screen feature people.voices.sample_split, people.voices.sample_move.
    case ("POST", "voices") where rest.count == 2 && rest[1] == "split":
      let source = body["source"].string
      guard let from = DemoSections.voiceIds.first(where: { v in samples(v).contains { $0["source"] as? String == source } }) else {
        throw GatewayError(status: 404, message: "unknown sample")
      }
      droppedSamples.insert(source)
      splitCount += 1
      return begin(kind: "split", voice: "v_split\(splitCount)", name: nil, change: .none,
                   asked: ["action": "split", "recording": NSNull(), "speaker": NSNull(), "voice": from, "person": NSNull(), "name": NSNull()], speaker: nil)
    case ("POST", "recordings") where rest.count == 4 && rest[2] == "speakers" && rest[3] == "match":
      // Meeting Sync's guesses from the transcript for the unnamed speakers that had none (the demo's Voice 9).
      guard let r = recs.first(where: { $0.id == rest[1] }), r.status == "done" else { throw GatewayError(status: 404, message: "not found") }
      matched.insert(r.id)
      var found: [String: Any] = [:]
      for (n, v) in r.speakers where v != "v_owner" && voiceName(v) == nil { if let g = DemoSections.guesses[v] { found[String(n)] = g } }
      return ["matches": found]
    case ("GET", "recordings") where rest.count == 1:
      let person = q("person")
      let list = recs.filter { person == nil || $0.speakers.values.contains(person!) || (person == "p_marcus" && $0.speakers.values.contains("v_marcus")) }
      return ["recordings": list.sorted { $0.start > $1.start }.map(recordingRow)]
    case ("GET", "recordings") where rest.count == 3 && rest[2] == "detail":
      guard let r = recs.first(where: { $0.id == rest[1] }) else { throw GatewayError(status: 404, message: "not found") }
      guard r.status == "done" else { throw GatewayError(status: 404, message: "not processed yet") }
      return detail(r)
    case ("POST", "recordings") where rest.count == 5 && rest[2] == "speakers":
      guard let r = recs.first(where: { $0.id == rest[1] }), let n = Int(rest[3]), let v = r.speakers[n] else {
        throw GatewayError(status: 404, message: "not found")
      }
      if rest[4] == "name" {
        let name = body["name"].string
        guard name.count <= 80 else { throw GatewayError(status: 400, message: "name too long") }
        if name.isEmpty { named[v] = nil; unnamed.insert(v) } else if name != "me" { named[v] = name; unnamed.remove(v) }
      } else if rest[4] == "not" {
        named[v] = nil
        unnamed.insert(v)
      }
      return ["speaker": n, "person": v, "name": named[v] ?? "", "relabelled": 1]
    case ("GET", "voices"):
      if rest.count == 1 { return ["voices": voiceList.filter { $0["name"] != nil }] }
      if rest[1] == "unknown" { return ["voices": voiceList.filter { $0["name"] == nil }] }
      guard var v = voiceList.first(where: { $0["id"] as? String == rest[1] }) else { throw GatewayError(status: 404, message: "not found") }
      v["samples"] = samples(rest[1])
      v["similar"] = similar(rest[1])
      return v
    case ("POST", "voices") where rest.count == 3:
      if rest[2] == "name" { named[rest[1]] = body["name"].string; unnamed.remove(rest[1]) }
      return ["skipped": rest[1]]
    case ("GET", "people") where rest.count == 1:
      let term = q("q") ?? ""
      let all: [[String: Any]] = ["p_marcus", "p_jan", "v_anna", "v_ravi", "v_bea"].compactMap(card).map { c in
        ["id": c["id"]!, "name": c["name"]!, "owner": false, "aliases": c["aliases"]!, "recordings": (c["recordings"] as! [Any]).count]
      }
      return ["people": all.filter { term.isEmpty || ($0["name"] as! String).localizedCaseInsensitiveContains(term) }, "total": all.count]
    case ("GET", "people") where rest.count == 2:
      guard let c = card(rest[1]) else { throw GatewayError(status: 404, message: "not found") }
      return c
    case ("POST", "people") where rest.count == 3 && (rest[2] == "same" || rest[2] == "different"):
      guard let other = body["other"].str, other != rest[1] else { throw GatewayError(status: 400, message: "other required") }
      graphs.decide(rest[1], other: other, same: rest[2] == "same")
      return ["ok": true, "id": rest[1], "other": other]
    case ("POST", "people") where rest.count == 3 && rest[2] == "not-person" && graphs.knows(rest[1]):
      graphs.notPeople.insert(rest[1])
      return ["id": rest[1], "name": graphs.name(rest[1]), "notPerson": body["what"].str ?? "junk"]
    case ("POST", "people") where rest.count == 3 && rest[2] == "rename" && card(rest[1]) == nil && graphs.knows(rest[1]):
      let name = body["name"].string.trimmingCharacters(in: .whitespaces)
      guard !name.isEmpty else { throw GatewayError(status: 400, message: "name required") }
      graphs.renamed[rest[1]] = name
      return ["id": rest[1], "name": name, "aliases": [], "voices": [], "recordings": []]
    case ("POST", "people") where rest.count == 3:
      if rest[2] == "rename" { renamed[rest[1]] = body["name"].string; graphs.renamed[rest[1]] = body["name"].string }
      if rest[2] == "alias" {
        let text = body["text"].string
        if body["remove"].bool == true { aliases[rest[1], default: []].removeAll { $0 == text } } else { aliases[rest[1], default: []].append(text) }
      }
      guard let c = card(rest[1]) else { throw GatewayError(status: 404, message: "not found") }
      return c
    // The upload speed test's day-long link, as the gateway rewrites it (meetings.speedtest).
    case ("POST", "speedtest") where rest.count == 2 && rest[1] == "link":
      let expires = Int(Date().timeIntervalSince1970) + 24 * 3600
      return ["url": "\(DemoBackend.pairServer)/api/v1/meetings/speedtest?k=\(expires).demo", "expires": expires] as [String: Any]
    default:
      throw GatewayError(status: 404, message: "not found")
    }
  }

  /// A quiet tone as long as the meeting (8 kHz, 8-bit WAV in Caches), so the player has real audio to play and seek.
  nonisolated static func audio(_ id: String, seconds: Double) -> URL? {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-demo-\(id).wav")
    if FileManager.default.fileExists(atPath: url.path) { return url }
    let rate = 8_000
    var second = [UInt8](repeating: 128, count: rate)
    for i in 0..<rate { second[i] = UInt8(128 + 6 * sin(Double(i) * 2 * .pi * 220 / Double(rate))) }
    let n = rate * Int(seconds)
    var d = Data()
    func u32(_ v: Int) { var x = UInt32(v).littleEndian; d.append(Data(bytes: &x, count: 4)) }
    func u16(_ v: Int) { var x = UInt16(v).littleEndian; d.append(Data(bytes: &x, count: 2)) }
    d.append(Data("RIFF".utf8)); u32(36 + n); d.append(Data("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate); u16(1); u16(8)
    d.append(Data("data".utf8)); u32(n)
    let block = Data(second)
    for _ in 0..<Int(seconds) { d.append(block) }
    try? d.write(to: url)
    return url
  }

  func duration(_ id: String) -> Double? { recs.first { $0.id == id }?.duration }

  /// Meeting Sync's tus endpoint as the demo answers it: create (a file already sent is a duplicate), HEAD, PATCH at
  /// the right offset; the last byte makes a recording that is processing.
  func tus(_ method: String, _ path: String, headers: [String: String], body: Data?) -> UploadReply {
    let h = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { a, _ in a })
    guard h["tus-resumable"] == "1.0.0" else { return UploadReply(status: 412) }
    let p = path.split(separator: "/").map(String.init)  // v1, uploads[, id]
    guard p.count >= 2, p[0] == "v1", p[1] == "uploads" else { return UploadReply(status: 404) }
    func offsetHeaders(_ id: String) -> [String: String] {
      guard let u = uploads[id] else { return [:] }
      var o = ["Upload-Offset": String(u.offset), "Upload-Length": String(u.length), "Tus-Resumable": "1.0.0"]
      if let r = u.recording { o["X-Recording-Id"] = r }
      return o
    }
    switch (method, p.count) {
    case ("POST", 2):
      guard let len = Int64(h["upload-length"] ?? ""), len > 0 else { return UploadReply(status: 400) }
      var meta: [String: String] = [:]
      for pair in (h["upload-metadata"] ?? "").split(separator: ",") {
        let kv = pair.split(separator: " ", maxSplits: 1).map(String.init)
        if kv.count == 2, let d = Data(base64Encoded: kv[1]) { meta[kv[0]] = String(decoding: d, as: UTF8.self) }
      }
      guard let id = meta["sha256"], id.count == 64 else { return UploadReply(status: 400) }
      if uploads[id] == nil { uploads[id] = (len, 0, meta["filename"] ?? "recording", nil) }
      var o = offsetHeaders(id)
      o["Location"] = "/v1/uploads/\(id)"
      if uploads[id]?.recording != nil { o["X-Duplicate"] = "true" }
      return UploadReply(status: 201, headers: o)
    case ("HEAD", 3):
      return uploads[p[2]] == nil ? UploadReply(status: 404) : UploadReply(status: 200, headers: offsetHeaders(p[2]))
    case ("PATCH", 3):
      let id = p[2]
      guard var u = uploads[id] else { return UploadReply(status: 404) }
      guard Int64(h["upload-offset"] ?? "") == u.offset else { return UploadReply(status: 409, headers: offsetHeaders(id)) }
      u.offset = min(u.length, u.offset + Int64(body?.count ?? 0))
      if u.offset == u.length, u.recording == nil {
        let rid = "rec_up_" + id.prefix(10)
        u.recording = rid
        uploaded.insert(Rec(id: rid, title: nil, filename: u.name, start: Date(), duration: 0, place: nil, status: "processing", stage: "transcribing",
                            speakers: [:], summary: "", points: [], decisions: [], lines: []), at: 0)
      }
      uploads[id] = u
      return UploadReply(status: 204, headers: offsetHeaders(id))
    default:
      return UploadReply(status: 405)
    }
  }
}

extension DemoBackend {
  /// The demo's naming tasks: in real time, held at a moment, or over at once; `failNext` fails the next one mid-way.
  public func demoNaming(_ clock: DemoSections.NamingClock, failNext: Bool = false) async { await sections.setNaming(clock, failNext: failNext) }

  /// For the captures and tests: a recording that failed in Meetings, with Meeting Sync's reason.
  public func demoFailedRecording(_ on: Bool) async { await sections.setShowsFailed(on) }

  public nonisolated func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    if path == "api/v1/secrets" || path.hasPrefix("api/v1/secrets/") { return try await secretsData(method, path, body: body) }
    if path == "api/v1/connect" || path.hasPrefix("api/v1/connect/") { return try await connectData(method, path, query: query, body: body) }
    if path == "api/v1/memory/sources" || path.hasPrefix("api/v1/memory/sources/") { return try await memorySourcesData(method, path, body: body) }
    if DemoBackend.isCircles(path) { return try await circlesData(method, path, query: query, body: body) }
    if ["api/v1/contours", "api/v1/statements"].contains(where: { path == $0 || path.hasPrefix($0 + "/") }) {
      return try await contoursData(method, path, query: query, body: body)
    }
    if method == "POST", path == AddonChat.path { return try await addonChat() }
    let data = try await sections.handle(method, path, query: query, body: body, demo: self)
    return path == "api/v1/graphs/health" ? await healthWithCatalog(data) : data
  }

  /// How long each demo upload chunk takes (so its progress is seen), and whether uploads stop half-way (pictures of
  /// one in progress). feature: meetings.upload
  public nonisolated func meetingsUpload(_ method: String, _ path: String, headers: [String: String], body: Data?) async throws -> UploadReply {
    if method == "PATCH" {
      try await Task.sleep(nanoseconds: 350_000_000)
      while uploadsHeld.withLock({ $0 }) { try await Task.sleep(nanoseconds: 200_000_000) }
    }
    return await sections.tus(method, path, headers: headers, body: body)
  }

  public nonisolated func audioSource(_ path: String) async -> AudioSource? {
    let parts = path.split(separator: "?").first.map { $0.split(separator: "/") } ?? []
    // A voice's sample (Voices to Name): a few seconds of the demo's tone.
    if parts.count == 4, parts[1] == "voices", parts[3] == "sample" {
      let id = "voice-" + String(parts[2])
      return await Task.detached { DemoSections.audio(id, seconds: 6).map { AudioSource(url: $0) } }.value
    }
    // One speaker's clips in one meeting (a sample on a person's page): a few seconds of the tone.
    if parts.count == 6, parts[1] == "recordings", parts[3] == "speakers", parts[5] == "sample" {
      let id = "speaker-\(parts[2])-\(parts[4])"
      return await Task.detached { DemoSections.audio(id, seconds: 4).map { AudioSource(url: $0) } }.value
    }
    guard parts.count >= 3, let seconds = await sections.duration(String(parts[2])) else { return nil }
    let id = String(parts[2])
    return await Task.detached { DemoSections.audio(id, seconds: seconds).map { AudioSource(url: $0) } }.value
  }
}
