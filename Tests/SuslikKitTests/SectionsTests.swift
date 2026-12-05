import Foundation
import Testing
@testable import SuslikKit

@Suite struct SkillNoticeTests {
  let at: TimeInterval = 1_794_707_960

  @Test func linksEverySkillNamed() {
    let text = "💾 Learned: updated `community-people-scouting` (Description covers reply follow-up); created `fresh-one`. Say \"undo\" to revert this skill change."
    let out = SkillNotice.linkify(text, dateSec: at)
    #expect(out == "💾 Learned: updated [community-people-scouting](suslik://skill/community-people-scouting?at=1794707960000) (Description covers reply follow-up); created [fresh-one](suslik://skill/fresh-one?at=1794707960000). Say \"undo\" to revert this skill change.")
  }

  @Test func leavesOtherTextAlone() {
    #expect(SkillNotice.linkify("I updated `community-people-scouting` for you.", dateSec: at) == "I updated `community-people-scouting` for you.")
    #expect(SkillNotice.linkify("💾 Learned: nothing named", dateSec: at) == "💾 Learned: nothing named")
  }

  @Test func noDateNoAt() {
    #expect(SkillNotice.link("gmail-bulk-triage", dateSec: 0) == "suslik://skill/gmail-bulk-triage")
  }

  @Test func parsesSkillLinks() {
    #expect(SuslikLink(URL(string: "suslik://skill/gmail-bulk-triage?at=5")!) == .skill(name: "gmail-bulk-triage", at: 5))
    #expect(SuslikLink(URL(string: "suslik://skill/gmail-bulk-triage?at=oops")!) == .skill(name: "gmail-bulk-triage", at: nil))
    #expect(SuslikLink(URL(string: "SUSLIK://skill/x1")!) == .skill(name: "x1", at: nil))
    #expect(SuslikLink(URL(string: "suslik://skill/A")!) == nil)
    #expect(SuslikLink(URL(string: "suslik://skill/")!) == nil)
    #expect(SuslikLink(URL(string: "suslik://skill/../etc")!) == nil)
  }

  @Test func otherLinks() {
    #expect(SuslikLink(URL(string: "suslik://note/Projects/Spring%20Offsite.md")!) == .note("Projects/Spring Offsite.md"))
    #expect(SuslikLink(URL(string: "suslik://inbox")!) == .inbox(nil))
    #expect(SuslikLink(URL(string: "suslik://inbox/n1")!) == .inbox("n1"))
    #expect(SuslikLink.noteURL("Projects/Spring Offsite.md") == "suslik://note/Projects/Spring%20Offsite.md")
    #expect(SuslikLink.note("a b.md").showTarget == "note:a b.md")
    #expect(SuslikLink.skill(name: "x", at: 5).showTarget == "skill:x:5")
  }

  @Test func skillPage() throws {
    let json = #"""
    {"name":"community-people-scouting","title":"community-people-scouting","description":"Find people","markdown":"# Community people scouting\n\nIntro",
     "archived":false,"updatedAt":1794707960579,"versions":8,
     "change":{"at":1794707960579,"created":false,"archived":false,"added":2,"removed":1,
       "diff":[{"op":"…","skipped":12},{"op":" ","text":"## Send"},{"op":"-","text":"- Send."},{"op":"+","text":"- [ ] Send it."},{"op":" ","text":""},
               {"op":"+","text":"## Follow up"},{"op":"…","skipped":3}]}}
    """#
    let p = try SkillPage.parse(Data(json.utf8))
    #expect(p.heading == "Community people scouting" && p.body == "Intro" && p.versions == 8 && p.changeTitle == "What changed")
    #expect(p.shownDiff.map(\.kind) == [.gap, .same, .removed, .added, .added])
    #expect(p.shownDiff[1] == .init(kind: .same, text: "Send", heading: true))
    #expect(p.shownDiff[3].text == "• Send it.")
  }
}

@Suite struct NoteTests {
  @Test func wikiLinks() {
    let links: [String: String?] = ["Max NYC": "People/Max NYC.md", "Nowhere": nil]
    #expect(NoteMarkdown.wikiLinks("see [[Max NYC|Greg]] and [[Nowhere]]", links: links)
            == "see [Greg](suslik://note/People/Max%20NYC.md) and Nowhere")
    #expect(NoteMarkdown.wikiLinks("[[a/b/C]] [[Note#Intro]]", links: [:]) == "C Note")
    #expect(NoteMarkdown.wikiLinks("![[16-15 Deal.m4a]]", links: [:]) == "*📎 16-15 Deal.m4a*")
  }

  @Test func prepare() {
    let md = "# Title\n\n<!-- people:start -->\n- [x] done [[Max NYC|Greg]]\n> [!note] Heads up\n>\n## Next ##\n```\n[[raw]]\n```"
    let out = NoteMarkdown.prepare(md, links: ["Max NYC": "G.md"], title: "title")
    #expect(out == "\n\n- ☑ done [Greg](suslik://note/G.md)\n> Heads up\n## Next\n```\n[[raw]]\n```")
  }

  @Test func countsEntries() {
    #expect(NoteMarkdown.entries("# Day\n\n- one\n  - nested\n- two\n\nA paragraph\nthat goes on.\n") == 3)
  }

  @Test func parsesNote() throws {
    let json = #"{"path":"People/Person B.md","markdown":"x","links":{"A":null,"B":"x/B.md"},"backlinks":[{"path":"a/N.md","title":"N","mtime":5}],"personId":null,"meetingId":"r1"}"#
    let n = try Note.parse(Data(json.utf8))
    #expect(n.folder == "People" && n.title == "Person B" && n.mtime == 0 && n.personId == nil && n.meetingId == "r1")
    #expect(n.links["A"] == .some(nil) && n.links["B"] == .some("x/B.md"))
    #expect(n.backlinks.first?.dir == "a")
  }
}

@Suite struct PeopleTests {
  @Test func letterSections() {
    let names = ["person A", "Person B", "Ari Bloom", "Anna Kovacs", "42 Club", "Clara Jensen"]
    let s = PeopleBook.sections(names.map { PersonEntry(id: $0, name: $0, meetings: 1, lastSeen: nil) })
    #expect(s.map(\.letter) == ["A", "C", "P", "#"])
    #expect(s[0].people.map(\.name) == ["Anna Kovacs", "Ari Bloom"])
    #expect(s[1].people.map(\.name) == ["Clara Jensen"])
    #expect(s[2].people.map(\.name) == ["person A", "Person B"])
  }

  @Test func initialsAndNames() {
    #expect(PeopleBook.initials("Person B") == "PB")
    #expect(PeopleBook.initials("Anna van Vliet") == "AV")
    #expect(PeopleBook.initials("Madonna") == "M")
    #expect(PeopleBook.initials("суслик кот") == "СК")
    #expect(PeopleBook.initials("  ") == "?")
    #expect(PeopleBook.searchNames("Person B", aliases: ["PB", "person", "Person", "?"]) == ["Person B", "person"])
    #expect(PersonEntry(id: "1", name: "Ravi", meetings: 1, lastSeen: nil, aliases: ["Рави"]).matches("рав"))
  }
}

@Suite struct MeetingTests {
  @Test func detailWithTranscript() throws {
    let json = #"""
    {"id":"r1","title":"Review","meeting_start":"2026-10-29T15:15:00","duration_s":1560.4,"audio":"/v1/recordings/r1/audio","matching":true,
     "place_detail":{"label":"12 Quay Street","lat":53.48,"lng":-2.25},
     "speakers":[{"speaker":0,"label":"You","person":"owner","named":true,"owner":true},
                 {"speaker":2,"label":"Speaker 3","person":"v_3f","voice":"v_3f","named":false,
                  "guess":{"name":"Person A","confidence":0.82,"evidence":"Addressed as Person A","person_id":"p_ab12cd"}}],
     "turns":[{"speaker":0,"start":1.5,"end":4,"text":"Hi"},{"speaker":2,"start":65,"end":70,"text":"Hello"}]}
    """#
    let d = try MeetingDetail.parse(Data(json.utf8))
    #expect(d.turns.count == 2 && d.turns[1].start == 65 && d.audio == "/v1/recordings/r1/audio" && d.matching && d.lat == 53.48)
    #expect(d.speakers[1].unnamed && d.speakers[1].guess?.name == "Person A" && d.speakers[1].guess?.personId == "p_ab12cd")
    #expect(d.speakers[1].voice == "v_3f" && !d.speakers[0].unnamed)
    #expect(d.transcriptText.hasSuffix("[0:01] You: Hi\n[1:05] Speaker 3: Hello\n"))
    #expect(MeetingDetail.clock(3_725) == "1:02:05" && MeetingDetail.clock(65.9) == "1:05")
  }

  @Test func recordingRows() throws {
    let json = #"{"id":"a","title":null,"filename":"2026-10-29 15-15.m4a","status":"processing","stage":"voices","place":{"label":"X","lat":null,"lng":1}}"#
    let r = Recording(try J.parse(Data(json.utf8)))
    #expect(r.displayTitle == "2026-10-29 15-15" && r.statusText == "Recognising voices…" && r.place?.lat == nil)
    #expect(r.picture == nil && r.emoji == "🎙")
  }

  /// The picture is the one the server's summary chose (`emoji`), else 🎙; never guessed from the title's words.
  @Test func meetingLookIsTheServersEmoji() throws {
    let r = Recording(try J.parse(Data(#"{"id":"a","title":"Pitch to investors","filename":"a.m4a","emoji":"🚀"}"#.utf8)))
    #expect(r.emoji == "🚀" && r.accent == MeetingLook.accent("🚀", id: "other"))
    let plain = Recording(try J.parse(Data(#"{"id":"b","title":"Pitch to investors","filename":"b.m4a","emoji":" "}"#.utf8)))
    #expect(plain.emoji == "🎙")
    #expect(MeetingLook.accent(nil, id: "b") == MeetingLook.accent(nil, id: "b") && (0..<MeetingLook.colors.count).contains(plain.accent))
    // The accent spreads over the palette by id while there is no emoji.
    #expect(Set((0..<40).map { MeetingLook.accent(nil, id: "rec_\($0)") }).count == MeetingLook.colors.count)
    let d = try MeetingDetail.parse(Data(#"{"id":"a","title":"T","summary":{"emoji":"☕"}}"#.utf8))
    #expect(d.emoji == "☕")
    #expect(MapPlaces.points([Recording(try J.parse(Data(#"{"id":"c","filename":"c.m4a","emoji":"🎨","place":{"label":"X","lat":1,"lng":2}}"#.utf8)))]).first?.emoji == "🎨")
  }

  @Test func mapGroupsPlaces() {
    let d = Date()
    let pts: [MapPlaces.Point] = [
      .init(id: "1", title: "a", label: "Café, Street 1, Berlin", lat: 52.5, lng: 13.35, start: d),
      .init(id: "2", title: "b", label: "café, street 1, berlin ", lat: 52.502, lng: 13.352, start: d.addingTimeInterval(-10)),
      .init(id: "3", title: "c", label: "Other", lat: 52.5001, lng: 13.3501, start: d.addingTimeInterval(-20)),
      .init(id: "4", title: "d", label: "Far, 2 Road, Golvik", lat: 60.39, lng: 5.32, start: d.addingTimeInterval(10)),
    ]
    let places = MapPlaces.group(pts)
    #expect(places.map { $0.points.map(\.id) } == [["4"], ["1", "2", "3"]])
    #expect(places[1].name == "Café" && places[1].area == "Berlin" && places[0].area == "Golvik")
  }
}

@Suite struct InboxTests {
  @Test func parsesItems() throws {
    let json = #"{"id":"n1","title":"Standup","body":"**Now**","kind":"meeting","priority":"high","target":"suslik://meeting/abc","actions":[{"id":"snooze","label":"Snooze"}],"createdAt":1794707960,"expiresAt":null,"read":false,"chatId":null}"#
    let i = InboxItem(try J.parse(Data(json.utf8)))
    #expect(i.title == "Standup" && i.high && i.emoji == "🎙" && i.actions == [.init(id: "snooze", label: "Snooze")] && i.chatId == nil && i.preview == "Now")
    #expect(LiveEvent.decode(Data(#"{"type":"inbox","item":{"id":"n9"}}"#.utf8)) == .inbox("n9"))
  }

  @Test func demoInboxRoundTrip() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let items = try await demo.inbox()
    #expect(items.count == 5 && items.contains { !$0.read })
    #expect(try await demo.inboxOpen("n_standup") == .target("suslik://meeting/rec_coffee"))
    guard case .chat(let chatId) = try await demo.inboxOpen("n_mail") else { Issue.record("no chat"); return }
    #expect(try await demo.chats().contains { $0.id == chatId })
    try await demo.inboxDismiss("n_backup")
    #expect(try await demo.inbox().count == 4)
    let m = try await demo.inboxAction("n_mail", action: "draft")
    #expect(m.chatId == chatId && m.text == "[action: Draft Replies]")
  }
}

@Suite struct DemoSectionsTests {
  @Test func meetingsPeopleAndNotes() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let recs = try await demo.recordings()
    #expect(recs.first?.id == "rec_processing" && recs.contains { $0.id == "rec_kickoff" })
    let d = try await demo.recording("rec_kickoff")
    #expect(!d.turns.isEmpty && d.speakers.contains { $0.unnamed && $0.guess != nil })
    let transcripts = try await demo.transcriptFiles(query: "", meetingIds: nil)
    #expect(transcripts.count == recs.filter(\.done).count)
    let text = try await demo.fileOrTranscript(transcripts[0].fileId)
    #expect(text.map { String(decoding: $0, as: UTF8.self).contains("] You: ") } == true)
    #expect(try await demo.fileOrTranscript("demo-photo") == nil)

    let people = try await demo.people()
    #expect(people.contains { $0.name == "Marcus Fairweather" } && !people.contains { $0.name == "Alex" })
    #expect(try await demo.unknownVoices().map(\.id).contains("v_jan"))
    await demo.demoNaming(.done)
    try await demo.nameSpeaker(recording: "rec_kickoff", speaker: 2, name: "Jan Novak", personId: "p_jan")
    #expect(try await demo.recording("rec_kickoff").speakers[2].label == "Jan Novak")
    #expect(try await !demo.unknownVoices().map(\.id).contains("v_jan"))
    let card = try await demo.personCard("v_marcus")
    #expect(card.registryId == "p_marcus" && card.aliases == ["Mark"])
    let dossier = try await demo.dossier(pid: "p_marcus", refresh: false)
    #expect(dossier.updatedAt != nil && dossier.dossier?.sourceCount == 12)
    try await demo.rejectFact(pid: "p_marcus", text: "Lives in Manchester, near the canal")
    #expect(try await demo.dossier(pid: "p_marcus", refresh: true).dossier?.facts.count == 2)

    let root = try await demo.notes(dir: nil)
    #expect(root.folders.map(\.name) == ["Daily", "People", "Projects", "Real Meetings"])
    let lab = try await demo.note(path: "Projects/Notes on item 1.md")
    #expect(lab.links["Marcus Fairweather"] == .some("People/Marcus Fairweather.md") && lab.links["Notes on item 3"] == .some(nil))
    #expect(lab.rendered.contains("[Marcus Fairweather](suslik://note/People/Marcus%20Fairweather.md)"))
    #expect(lab.backlinks.contains { $0.path == "People/Marcus Fairweather.md" })
    #expect(try await demo.dailyNote() != nil)
    #expect(try await demo.meetingNotes("rec_kickoff").count == 1)
    #expect(try await demo.personNotes("p_marcus", name: "Marcus Fairweather").note?.path == "People/Marcus Fairweather.md")
    #expect(try await demo.searchNotes("sample").isEmpty == false)

    let skill = try await demo.skill("gmail-bulk-triage", at: 5)
    #expect(skill.change?.diff?.isEmpty == false && skill.heading == "Gmail bulk triage")
    let chat = try await demo.discuss(recordingIds: ["rec_kickoff", "rec_pitch"], clientKey: "k")
    #expect(chat.meetingIds == ["rec_kickoff", "rec_pitch"])
    #expect(try await demo.searchMessages("Sample").isEmpty == false)
  }
}

/// The demo's naming job (feature: meetings.voice_naming_progress): a 202 with a task, steps that advance, a voice
/// joined on its own and two similar ones, held mid-way, failed or over for the screenshots.
@Suite struct DemoNamingTests {
  @Test func aNamingRunsThroughItsSteps() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoNaming(.frozen(3.6))
    let t = try await demo.startNaming(.nameSpeaker(recording: "rec_coffee", speaker: 1, name: "Jan Novak", personId: "p_jan"))
    #expect(t.id.hasPrefix("vt-") && t.status == .running && t.asked?.recording == "rec_coffee" && t.asked?.speaker == 1 && t.asked?.person == "p_jan")
    #expect(t.current?.key == "searching" && t.current?.total == 297 && (t.current?.done ?? 0) > 0)
    #expect(t.merged.count == 1 && t.suggested.count == 1)
    // Not named yet: the detail still says "Speaker 2" while it works.
    #expect(try await demo.recording("rec_coffee").speakers[1].unnamed)
    #expect(try await demo.voiceTasks().first?.id == t.id)
    await demo.demoNaming(.done)
    let done = try await demo.voiceTask(t.id)
    #expect(done.status == .done && done.suggested.count == 2 && done.result?.name == "Jan Novak" && done.result?.relabelled == 2)
    #expect(try await demo.recording("rec_coffee").speakers[1].label == "Jan Novak")
    // A failure mid-way changes nothing.
    await demo.demoNaming(.frozen(5), failNext: true)
    let bad = try await demo.startNaming(.nameVoice(voice: "v_x", name: "Lena Weiss", personId: nil))
    #expect(bad.status == .failed && bad.error != nil && bad.step("searching")?.state == .failed)
    await demo.demoNaming(.done)
    #expect(try await demo.voiceTask(bad.id).status == .failed)
    #expect(try await demo.unknownVoices().contains { $0.id == "v_x" })
    await #expect(throws: GatewayError.self) { try await demo.voiceTask("vt-nope") }
  }
}

/// A meeting saved as Markdown: title, when, who, the summary's parts, the transcript only when asked; a file name
/// that sorts by date and is safe on disk.
@Suite struct MeetingExportTests {
  @Test func summaryAsMarkdown() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let d = try await demo.recording("rec_kickoff")
    let md = MeetingExport.markdown(d, zone: TimeZone(identifier: "UTC")!)
    #expect(md.hasPrefix("# Kick-off meeting\n"))
    #expect(md.contains("## Key points"))
    #expect(md.contains("## Action items\n\n- [ ] Item 1 — Alex · Fri"))
    #expect(md.contains("**With:**"))
    #expect(!md.contains("## Transcript"))
    let full = MeetingExport.markdown(d, transcript: true, zone: TimeZone(identifier: "UTC")!)
    #expect(full.contains("## Transcript"))
    #expect(MeetingExport.fileName(d, zone: TimeZone(identifier: "UTC")!).hasSuffix(" Kick-off meeting.md"))
  }

  @Test func fileNameIsSafe() async throws {
    var d = try await DemoBackend(wordDelay: 0).recording("rec_kickoff")
    d.title = "Q3: plan/review?"
    let name = MeetingExport.fileName(d)
    #expect(!name.contains("/") && !name.contains(":") && !name.contains("?"))
    #expect(name.hasSuffix(".md"))
  }
}

/// Space in the chat list: a name of only spaces means "name it yourself"; several chats at once are all named again.
@MainActor
@Suite struct AutoRenameTests {
  @Test func onlySpacesMeansAutomatic() {
    #expect(Store.renameIntent(" ") == .automatic)
    #expect(Store.renameIntent("") == .automatic)
    #expect(Store.renameIntent("  Plan  ") == .title("Plan"))
  }
}

/// Shared meeting files are the phone's, byte for byte: the detail JSON in Fixtures/meeting-export (also in
/// jagajaga/suslik-android sus/src/test/resources/meeting-export) gives, for every choice of content and layout, the
/// golden files there, which the Android MeetingExportTest checks its own output against.
@Suite struct MeetingExportGoldenTests {
  static let dir = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/meeting-export")
  static let utc = TimeZone(identifier: "UTC")!

  static func fixture() throws -> [MeetingDetail] {
    let all = try JSONSerialization.jsonObject(with: Data(contentsOf: dir.appendingPathComponent("details.json"))) as? [Any] ?? []
    return try all.map { try MeetingDetail.parse(JSONSerialization.data(withJSONObject: $0), zone: utc) }
  }

  /// ">>> name" then the file, for each file (as the Android test writes them).
  static func serialize(_ files: [MeetingExport.File]) -> String { files.map { ">>> \($0.name)\n\($0.text)" }.joined() }

  @Test(arguments: MeetingExport.Content.allCases, MeetingExport.Layout.allCases)
  func sameFilesAsThePhone(content: MeetingExport.Content, layout: MeetingExport.Layout) throws {
    let want = try String(contentsOf: Self.dir.appendingPathComponent("\(content.rawValue)-\(layout.rawValue).txt"), encoding: .utf8)
    let got = Self.serialize(MeetingExport.files(try Self.fixture(), content: content, layout: layout, zone: Self.utc))
    #expect(got == want)
    if got != want, let out = ProcessInfo.processInfo.environment["SUSLIK_EXPORT_OUT"] {
      try? got.write(toFile: "\(out)/\(content.rawValue)-\(layout.rawValue).txt", atomically: true, encoding: .utf8)
    }
  }

  @Test func namesAndOrder() throws {
    let ds = try Self.fixture()
    #expect(MeetingExport.files(ds, content: .both, layout: .perMeeting, zone: Self.utc).map(\.name) ==
            ["2026-11-17 Kick-off- plan-review-.md", "2026-11-16 Еженедельная встреча отдела продаж- итоги-.md",
             "2026-11-17 Kick-off- plan-review- 2.md"])
    #expect(MeetingExport.combinedName([ds[0], ds[2]], zone: Self.utc) == "2026-11-17 2 meetings.md")
    #expect(MeetingExport.files([ds[0]], content: .summary, layout: .oneFile, zone: Self.utc).map(\.name) == ["2026-11-17 Kick-off- plan-review-.md"])
    #expect(MeetingExport.chronological(ds).map(\.id) == ["rec_ceo", "rec_a", "rec_a2"])
    var none = ds[0]; none.start = nil; none.id = "none"
    #expect(MeetingExport.chronological([none, ds[0], ds[1]]).map(\.id) == ["rec_ceo", "rec_a", "none"])
    #expect(MeetingDetail.time("2025-11-17T10:03:12.999999", zone: Self.utc) == Date(timeIntervalSince1970: 1763373792))
    #expect(MeetingDetail.time("2025-11-17T10:03:12 tomorrow", zone: Self.utc) == nil)
    #expect(MeetingExport.safe(String(repeating: "ж", count: 200)).count == 120)
  }
}

/// A recording that failed, or waits to be tried again, says why in Meeting Sync's plain words (`reason`); its raw
/// `error` is never shown. An older server sends no reason: "Processing failed" as before.
@Suite struct RecordingReasonTests {
  static func row(_ fields: String) -> Recording {
    Recording(J(try? JSONSerialization.jsonObject(with: Data(#"{"id":"r1","filename":"call.m4a",\#(fields)}"#.utf8))))
  }

  @Test func aFailedRecordingSaysWhy() {
    let failed = Self.row(#""status":"failed","stage":"transcribing","error":"ScribeError: scribe HTTP 401","reason":"No speech was heard in this recording.""#)
    #expect(failed.failed && failed.statusText == "Processing failed. No speech was heard in this recording.")
    #expect(!failed.statusText.contains("Scribe") && !failed.statusText.contains("401"))
    let older = Self.row(#""status":"failed","error":"ScribeError: scribe HTTP 401""#)
    #expect(older.reason == nil && older.statusText == "Processing failed")
    let retry = Self.row(#""status":"retry","stage":"transcribing","reason":"The transcription service was busy and turned the recording away.""#)
    #expect(retry.statusText == "Waiting to try again. The transcription service was busy and turned the recording away.")
    // An older server's retry: by its stage, as before.
    #expect(Self.row(#""status":"retry","stage":"transcribing""#).statusText == "Transcribing…")
    // A reason broken across lines reads as one sentence.
    #expect(Self.row(#""status":"failed","reason":"The audio file could not\nbe read.""#).statusText == "Processing failed. The audio file could not be read.")
  }

  @Test func theDemosFailedRecordingIsOnlyForThePictures() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let shown = try await demo.recordings()
    #expect(!shown.contains { $0.failed })
    await demo.demoFailedRecording(true)
    let failed = try #require(try await demo.recordings().first { $0.failed })
    #expect(failed.reason == "No speech was heard in this recording.")
  }
}
