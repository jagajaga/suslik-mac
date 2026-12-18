import Foundation

/// Where a recording's audio streams from, with the headers it needs (the device token).
public struct AudioSource: Hashable, Sendable {
  public var url: URL
  public var headers: [String: String]
  public init(url: URL, headers: [String: String] = [:]) { self.url = url; self.headers = headers }
}

/// The sections beside the chats (Inbox, Meetings, People, Notes, skills): the gateway's routes and, under
/// /api/v1/meetings, Meeting Sync's. One raw call; the typed calls below are shared by GatewayClient and DemoBackend
/// (whose stand-in answers the same JSON), so the parsing is the same code everywhere.
public protocol SectionsBackend: NamingBackend {
  /// `path` without a leading slash ("api/v1/inbox"); `body` is JSON.
  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data
  /// The audio at `path` under the meetings proxy ("/v1/recordings/<id>/audio").
  func audioSource(_ path: String) async -> AudioSource?
  /// One resumable-upload request (tus) under the meetings proxy: `path` as "/v1/uploads[/<id>]", raw headers and
  /// bytes; the answer's status and headers, whatever the status. feature: meetings.upload
  func meetingsUpload(_ method: String, _ path: String, headers: [String: String], body: Data?) async throws -> UploadReply
  /// Whether its reads keep their answers on this device (a gateway with a ResponseCache): only then do the places read
  /// them before asking (Freshness.keeps). feature: offline.cache
  var keepsAnswers: Bool { get }
}

public extension SectionsBackend {
  /// A backend without the sections (test doubles): every call says so.
  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    throw GatewayError(status: 501, message: "Not available")
  }
  func audioSource(_ path: String) async -> AudioSource? { nil }
  func meetingsUpload(_ method: String, _ path: String, headers: [String: String], body: Data?) async throws -> UploadReply {
    UploadReply(status: 501)
  }
  var keepsAnswers: Bool { false }

  private func get(_ path: String, _ query: [String: String?] = [:]) async throws -> J {
    let q = query.compactMap { k, v in v.map { URLQueryItem(name: k, value: $0) } }.sorted { $0.name < $1.name }
    return try J.parse(try await sectionsData("GET", path, query: q, body: nil))
  }

  private func post(_ path: String, _ body: [String: Any] = [:], query: [String: String] = [:]) async throws -> J {
    let q = query.map { URLQueryItem(name: $0.key, value: $0.value) }
    return try J.parse(try await sectionsData("POST", path, query: q, body: JSONBody.data(body)))
  }

  private static func seg(_ s: String) -> String {
    var allowed = CharacterSet.urlPathAllowed
    allowed.remove(charactersIn: "/?#")
    return s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s
  }

  // MARK: inbox

  func inbox(limit: Int = 200) async throws -> [InboxItem] {
    try await get("api/v1/inbox", ["limit": String(limit)])["items"].array.map(InboxItem.init)
  }
  func inboxItem(_ id: String) async throws -> InboxItem { InboxItem(try await get("api/v1/inbox/\(Self.seg(id))")) }
  func inboxRead(_ id: String) async throws { _ = try await post("api/v1/inbox/\(Self.seg(id))/read") }
  func inboxDismiss(_ id: String) async throws { _ = try await post("api/v1/inbox/\(Self.seg(id))/dismiss") }
  func inboxOpen(_ id: String) async throws -> InboxOpen {
    let j = try await post("api/v1/inbox/\(Self.seg(id))/open")
    if let t = j["target"].str { return .target(t) }
    guard let c = j["chatId"].int64 else { throw GatewayError(status: 500, message: "Nothing to open") }
    return .chat(c)
  }
  func inboxReply(_ id: String, text: String) async throws -> Message {
    try await post("api/v1/inbox/\(Self.seg(id))/reply", ["text": text]).decode(Message.self)
  }
  func inboxAction(_ id: String, action: String) async throws -> Message {
    try await post("api/v1/inbox/\(Self.seg(id))/action", ["actionId": action]).decode(Message.self)
  }

  // MARK: meetings (Meeting Sync, owner only)

  func recordings(person: String? = nil, limit: Int = 500) async throws -> [Recording] {
    Recording.newestFirst(try await get("api/v1/meetings/v1/recordings", ["limit": String(limit), "person": person])["recordings"].array.map(Recording.init))
  }
  func recording(_ id: String) async throws -> MeetingDetail {
    try MeetingDetail.parse(try await sectionsData("GET", "api/v1/meetings/v1/recordings/\(Self.seg(id))/detail", query: [], body: nil))
  }
  func recordingAudio(_ id: String) async -> AudioSource? { await audioSource("/v1/recordings/\(Self.seg(id))/audio") }
  /// A few seconds of one voice (Voices to Name, a voice heard in several meetings): Meeting Sync's stitched clips, as
  /// AAC in MP4 (`?format=m4a`), which AVPlayer plays (its default, Ogg Opus, it cannot).
  func voiceSample(_ voice: String) async -> AudioSource? { await audioSource("/v1/voices/\(Self.seg(voice))/sample?format=m4a") }

  /// "Match Speakers": Meeting Sync guesses again, now, who the unnamed speakers are from what was said (names used,
  /// introductions); the guesses arrive in the detail (`guess`) while `matching` is true. How many it matched at once.
  func matchSpeakers(_ id: String) async throws -> Int {
    try await post("api/v1/meetings/v1/recordings/\(Self.seg(id))/speakers/match")["matches"].object.count
  }

  /// "Ask Суслик" about these meetings: a new chat that has read them (the same choice twice gives the same chat).
  func discuss(recordingIds: [String], clientKey: String) async throws -> Chat {
    try await post("api/v1/discussions", ["recordingIds": Array(recordingIds.prefix(20)), "clientKey": clientKey])
      .decode(Chat.self)
  }

  // MARK: voices and naming

  /// Names speaker `n` of a recording and waits until Meeting Sync is done (the app follows it with NamingActivity).
  func nameSpeaker(recording: String, speaker: Int, name: String, personId: String?) async throws {
    try await finish(try await startNaming(.nameSpeaker(recording: recording, speaker: speaker, name: name, personId: personId)))
  }
  /// "Not <name>": this speaker is not that person ("me" for the owner).
  func notSpeaker(recording: String, speaker: Int, person: String) async throws {
    try await finish(try await startNaming(.notSpeaker(recording: recording, speaker: speaker, person: person)))
  }
  func nameVoice(_ voice: String, name: String, personId: String?) async throws {
    try await finish(try await startNaming(.nameVoice(voice: voice, name: name, personId: personId)))
  }

  func startNaming(_ request: NamingRequest) async throws -> VoiceTask {
    guard let p = request.post else { throw GatewayError(status: 400, message: "Not something this app asks") }
    return VoiceTask.answer(try await post(p.path, p.body, query: ["async": "true"]))
  }
  func voiceTask(_ id: String) async throws -> VoiceTask { VoiceTask(try await get("api/v1/meetings/v1/voices/tasks/\(Self.seg(id))")) }
  func voiceTasks() async throws -> [VoiceTask] { try await get("api/v1/meetings/v1/voices/tasks")["tasks"].array.map(VoiceTask.init) }

  /// A task followed until Meeting Sync is done with it. Its ids are "vt-…": this once waited only for ids starting
  /// with "t", so it never waited at all and the page reloaded before anything was relabelled (owner).
  private func finish(_ started: VoiceTask) async throws {
    var task = started
    let begun = Date()
    while !task.finished, !task.id.isEmpty {
      let elapsed = Date().timeIntervalSince(begun)
      guard elapsed < NamingPolicy.giveUp else { throw GatewayError(status: 504, message: "Meeting Sync is still working on it") }
      try await Task.sleep(nanoseconds: UInt64(NamingPolicy.delay(after: elapsed) * 1_000_000_000))
      task = try await voiceTask(task.id)
    }
    if task.status == .failed { throw GatewayError(status: 500, message: task.error ?? "Meeting Sync could not do that") }
  }
  func skipVoice(_ voice: String) async throws { _ = try await post("api/v1/meetings/v1/voices/\(Self.seg(voice))/skip") }
  func voice(_ id: String) async throws -> VoiceInfo { VoiceInfo(try await get("api/v1/meetings/v1/voices/\(Self.seg(id))")) }
  func voices() async throws -> [VoiceInfo] { try await get("api/v1/meetings/v1/voices")["voices"].array.map(VoiceInfo.init) }
  func unknownVoices() async throws -> [VoiceInfo] { try await get("api/v1/meetings/v1/voices/unknown")["voices"].array.map(VoiceInfo.init) }

  // MARK: people

  /// People with a meeting voice: named voices (not the owner's), with their meeting counts and last meeting.
  func people() async throws -> [PersonEntry] {
    try await voices().compactMap { v in
      guard let n = v.name, !v.owner else { return nil }
      return PersonEntry(id: v.id, name: n, meetings: v.meetings, lastSeen: v.lastSeen)
    }
  }
  /// The registry's people matching `q` (everyone with a voice when empty), for the person picker.
  func searchPeople(_ q: String, limit: Int = 50) async throws -> [PersonEntry] {
    try await get("api/v1/meetings/v1/people", ["limit": String(limit), "q": q])["people"].array.compactMap { p in
      guard p["owner"].bool != true, let id = p["id"].str else { return nil }
      return PersonEntry(id: id, name: p["name"].string, meetings: p["recordings"].int ?? 0, lastSeen: nil, aliases: p["aliases"].strings)
    }
  }
  func personCard(_ id: String) async throws -> PersonCard { PersonCard(try await get("api/v1/meetings/v1/people/\(Self.seg(id))")) }
  func renamePerson(_ id: String, name: String) async throws -> PersonCard {
    PersonCard(try await post("api/v1/meetings/v1/people/\(Self.seg(id))/rename", ["name": name]))
  }
  func setAlias(_ id: String, _ text: String, remove: Bool) async throws -> PersonCard {
    PersonCard(try await post("api/v1/meetings/v1/people/\(Self.seg(id))/alias", ["text": text, "remove": remove]))
  }

  func dossier(pid: String, refresh: Bool) async throws -> PersonDossier {
    try await get("api/v1/people/\(Self.seg(pid))/dossier", ["refresh": refresh ? "1" : nil]).decode(PersonDossier.self)
  }
  /// "Not right": the fact (or topic, or thread) with this text is wrong; the next dossier leaves it out.
  func rejectFact(pid: String, text: String) async throws { _ = try await post("api/v1/people/\(Self.seg(pid))/dossier/reject", ["text": text]) }
  /// "Not them": this contact is someone else's.
  func excludeContact(pid: String, kind: String, value: String) async throws {
    _ = try await post("api/v1/people/\(Self.seg(pid))/dossier/exclude", ["kind": kind, "value": value, "restore": false])
  }

  /// Messages in the owner's chats with this text, newest first.
  func searchMessages(_ q: String, limit: Int = 30) async throws -> [Message] {
    try await get("api/v1/search", ["q": q, "limit": String(limit)])["messages"].decode([Message].self)
  }

  /// The messages of his chats that name a person (by their name or another they go by), newest first, each once, at
  /// most 40: a person page's Chats. feature: people.person
  func personChats(name: String, aliases: [String]) async -> [Message] {
    var seen = Set<String>()
    var out: [Message] = []
    for n in PeopleBook.searchNames(name, aliases: aliases) {
      for m in (try? await searchMessages(n, limit: 30)) ?? [] where seen.insert("\(m.chatId):\(m.id)").inserted { out.append(m) }
    }
    return Array(out.sorted { $0.date > $1.date }.prefix(40))
  }

  // MARK: notes (the vault, owner only)

  func notes(dir: String?) async throws -> NoteListing { NoteListing.parse(try await get("api/v1/notes", ["dir": dir])) }
  func searchNotes(_ q: String, limit: Int = 30) async throws -> [NoteRow] {
    try await get("api/v1/notes/search", ["q": q, "limit": String(limit)])["notes"].array.map(NoteRow.init)
  }
  func note(path: String) async throws -> Note { try Note.parse(try await sectionsData("GET", "api/v1/notes/note", query: [URLQueryItem(name: "path", value: path)], body: nil)) }
  /// A note, or a document of the assistant's workspace: what a suslik://note or suslik://workspace link opens. The
  /// path goes to the server as the link had it; the answer's `source` says which it is.
  func note(_ target: NoteTarget) async throws -> Note {
    switch target {
    case .vault(let p): try await note(path: p)
    case .workspace(let p):
      try Note.parse(try await sectionsData("GET", "api/v1/notes/workspace", query: [URLQueryItem(name: "path", value: p)], body: nil))
    }
  }
  /// A workspace document's bytes (a `.file` one: a PDF, a picture, a zip...), by its path in the workspace.
  func workspaceFile(path: String) async throws -> Data {
    try await sectionsData("GET", "api/v1/notes/workspace/file", query: [URLQueryItem(name: "path", value: path)], body: nil)
  }
  /// Today's daily note, if there is one.
  func dailyNote(date: Date = Date()) async throws -> NoteRow? {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyy-MM-dd"
    let j = try await get("api/v1/notes/daily", ["date": f.string(from: date)])["note"]
    return j.exists ? NoteRow(j) : nil
  }
  func meetingNotes(_ id: String) async throws -> [NoteRow] { try await get("api/v1/notes/meeting/\(Self.seg(id))")["notes"].array.map(NoteRow.init) }
  /// A person's own note and the notes that mention them.
  func personNotes(_ registryId: String?, name: String) async throws -> (note: NoteRow?, mentions: [NoteRow]) {
    let j = try await get("api/v1/notes/person/\(Self.seg(registryId ?? "-"))", ["name": name])
    let own = j["note"].exists ? NoteRow(j["note"]) : nil
    return (own, j["mentions"].array.map(NoteRow.init).filter { $0.path != own?.path })
  }

  // MARK: skills (owner only)

  func skill(_ name: String, at: Int64?) async throws -> SkillPage {
    let q = at.map { [URLQueryItem(name: "at", value: String($0))] } ?? []
    return try SkillPage.parse(try await sectionsData("GET", "api/v1/skills/\(Self.seg(name))", query: q, body: nil))
  }
}

extension GatewayClient: SectionsBackend {
  public var keepsAnswers: Bool { cache != nil }

  public func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    // The path is already percent-encoded (ids, names), so it is joined as text, not appended as a component.
    guard var comps = URLComponents(string: base.absoluteString + "/" + path) else { throw GatewayError(status: 400, message: "Bad path") }
    if !query.isEmpty { comps.percentEncodedQuery = GatewayClient.encodedQuery(query) }
    guard let url = comps.url else { throw GatewayError(status: 400, message: "Bad path") }
    var r = URLRequest(url: url)
    r.httpMethod = method
    if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    if let body {
      r.setValue("application/json", forHTTPHeaderField: "Content-Type")
      r.httpBody = body
    }
    // A connector's Connect and his own MCP server's Add wait, silent, while the server reaches it (up to about two
    // minutes): a limit of their own, still bounded, with no byte expected before the answer.
    if method == "POST", path.hasPrefix("api/v1/connect/more/") || path == "api/v1/connect/custom" {
      return try await call(r, limit: Self.connectWait, idle: Self.connectWait)
    }
    // A file's bytes take a download's time limit, not a page's.
    return try await call(r, limit: path.hasSuffix("/file") || path.hasSuffix("/shot") ? timeouts.transfer : nil)
  }

  /// How long a connector's Connect or an MCP server's Add may take (the server checks it first: up to about 45 s, more
  /// for a slow one).
  static let connectWait: Double = 150

  /// [items] as a query string, each name and value percent-encoded but for unreserved characters: a "+", "&", "="
  /// or "#" in a value (a file named "c++ notes.md") reaches the server as itself, not as a space or a new item.
  public static func encodedQuery(_ items: [URLQueryItem]) -> String {
    var allowed = CharacterSet.alphanumerics
    allowed.insert(charactersIn: "-._~/")
    func enc(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? s }
    return items.map { i in enc(i.name) + (i.value.map { "=" + enc($0) } ?? "") }.joined(separator: "&")
  }

  public func audioSource(_ path: String) async -> AudioSource? {
    let p = path.hasPrefix("/") ? String(path.dropFirst()) : path
    guard let url = URL(string: base.absoluteString + "/api/v1/meetings/" + p) else { return nil }
    return AudioSource(url: url, headers: token.map { ["Authorization": "Bearer \($0)"] } ?? [:])
  }

  public func meetingsUpload(_ method: String, _ path: String, headers: [String: String], body: Data?) async throws -> UploadReply {
    let p = path.hasPrefix("/") ? String(path.dropFirst()) : path
    guard let url = URL(string: base.absoluteString + "/api/v1/meetings/" + p) else { throw GatewayError(status: 400, message: "Bad path") }
    var r = URLRequest(url: url, timeoutInterval: timeouts.transfer)
    r.httpMethod = method
    if let token { r.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
    for (k, v) in headers { r.setValue(v, forHTTPHeaderField: k) }
    TimeZoneReport.mark(&r, api: apiPrefix)
    let answer: URLResponse
    if let body { answer = try await session.upload(for: r, from: body).1 } else { answer = try await session.data(for: r).1 }
    guard let h = answer as? HTTPURLResponse else { throw URLError(.badServerResponse) }
    return UploadReply(status: h.statusCode, headers: h.allHeaderFields.reduce(into: [:]) { o, kv in o["\(kv.key)"] = "\(kv.value)" })
  }
}

public extension SectionsBackend {
  /// Processed meetings as transcript files ("<title>.txt", fileId "transcript:<recording id>"), newest first.
  func transcriptFiles(query: String, meetingIds: [String]?) async throws -> [FileItem] {
    let q = query.trimmingCharacters(in: .whitespaces)
    return try await recordings().filter { r in
      r.done && (meetingIds?.contains(r.id) ?? true) && (q.isEmpty || r.displayTitle.localizedCaseInsensitiveContains(q))
    }.map { r in
      let safe = r.displayTitle.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
      return FileItem(fileId: TranscriptFile.prefix + r.id, name: safe + ".txt", mimeType: "text/plain", size: 0, kind: "transcript", chatId: 0,
                      chatTitle: r.place?.label.split(separator: ",").first.map(String.init) ?? "Meetings", messageId: 0,
                      date: r.start?.timeIntervalSince1970 ?? 0, from: "meeting")
    }
  }

  /// A file's bytes: a transcript is written from its recording, anything else is downloaded.
  func fileOrTranscript(_ fileId: String) async throws -> Data? {
    guard let id = TranscriptFile.recording(fileId) else { return nil }
    return Data(try await recording(id).transcriptText.utf8)
  }
}

public enum TranscriptFile {
  public static let prefix = "transcript:"
  /// The recording a transcript file is of.
  public static func recording(_ fileId: String) -> String? { fileId.hasPrefix(prefix) ? String(fileId.dropFirst(prefix.count)) : nil }
}
