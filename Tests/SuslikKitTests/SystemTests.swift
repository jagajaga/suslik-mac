import Foundation
import Testing
@testable import SuslikKit

@Suite struct DeepLinkTests {
  func p(_ s: String) -> DeepLink? { DeepLink(string: s) }

  @Test func parsesTheGrammar() {
    #expect(p("suslik://chats") == .chats)
    #expect(p("suslik://chat/42") == .chat(id: 42, message: nil))
    #expect(p("suslik://chat/42?message=7") == .chat(id: 42, message: 7))
    #expect(p("suslik://chat/42?message=0") == .chat(id: 42, message: nil))
    #expect(p("SUSLIK://Chat/42/") == .chat(id: 42, message: nil))
    #expect(p("suslik://meetings") == .meetings)
    #expect(p("suslik://meeting/rec_1?tab=transcript") == .meeting(id: "rec_1", tab: "transcript"))
    #expect(p("suslik://people") == .people(page: nil))
    #expect(p("suslik://people/voices") == .people(page: "voices"))
    #expect(p("suslik://person/p_marcus") == .person(id: "p_marcus", tab: nil))
    #expect(p("suslik://notes") == .notes)
    #expect(p("suslik://note/People/Marcus%20Fairweather.md") == .note(path: "People/Marcus Fairweather.md"))
    #expect(p("suslik://skill/mail-triage?at=1700000000000") == .skill(name: "mail-triage", at: 1_700_000_000_000))
    #expect(p("suslik://map/person/p_1") == .map(person: "p_1", meeting: nil))
    #expect(p("suslik://inbox") == .inbox(id: nil))
    #expect(p("suslik://inbox/nAbc") == .inbox(id: "nAbc"))
    #expect(p("suslik://favourites") == .favourites)
    #expect(p("suslik://memory") == .memory())
    #expect(p("suslik://memory/details") == .memory(part: "details"))
    #expect(p("suslik://memory/review/bad_date") == .memory(part: "review/bad_date"))
    #expect(p("suslik://memory/review/secrets") == nil)
    #expect(p("suslik://settings") == .settings(page: nil))
    #expect(p("suslik://settings/read-aloud") == .settings(page: "read-aloud"))
  }

  @Test func refusesMalformedLinks() {
    for s in ["https://chat/1", "suslik://chat/abc", "suslik://chat/0", "suslik://chat/1?message=-3", "suslik://chats/x",
              "suslik://note/", "suslik://note/%00x", "suslik://note/%zz", "suslik://workspace", "suslik://workspace/", "suslik://skill/Bad Name",
              "suslik://person/", "suslik://person/a/b", "suslik://map/place/x", "suslik://nowhere", "suslik://settings/a/b", "suslik://memory/x"] {
      #expect(p(s) == nil, "\(s)")
    }
  }

  /// Changed deliberately (workspace links, 2026-11-24): a note link with "..", a leading "/" or an absolute path is no
  /// longer refused here; the server normalises what the bot got wrong and refuses the rest.
  @Test func passesNoteLinksTheBotGotWrongToTheServer() {
    #expect(p("suslik://note/../secret") == .note(path: "../secret"))
    #expect(p("suslik://note/a/../../b") == .note(path: "a/../../b"))
    #expect(p("suslik://note//abs") == .note(path: "/abs"))
    #expect(p("suslik://workspace/research/supplier-intros-2030-05-14.md") == .workspace(path: "research/supplier-intros-2030-05-14.md"))
    #expect(p("suslik://workspace/research/supplier-intros-2030-05-14.md")?.showTarget == "workspace:research/supplier-intros-2030-05-14.md")
  }

  @Test func showTargetsForTheWindow() {
    #expect(p("suslik://chat/42?message=7")?.showTarget == "chat:42:7")
    #expect(p("suslik://chat/42")?.showTarget == "chat:42")
    #expect(p("suslik://note/Daily/2026-11-16.md")?.showTarget == "note:Daily/2026-11-16.md")
    #expect(p("suslik://inbox/n1")?.showTarget == "inbox:n1")
    #expect(p("suslik://settings/devices")?.showTarget == "settings:devices")
    #expect(p("suslik://meeting/r1?tab=transcript")?.showTarget == "meeting:r1:transcript")
    #expect(p("suslik://people/voices")?.showTarget == "voices")
    #expect(p("suslik://skill/mail?at=5")?.showTarget == "skill:mail:5")
    #expect(p("suslik://memory")?.showTarget == "memory")
    #expect(p("suslik://memory/review/bad_date")?.showTarget == "memory:review-bad_date")
    #expect(p("suslik://memory/cards")?.showTarget == "memory:cards")
    #expect(SuslikLink(string: "suslik://memory")?.showTarget == "memory")
  }

  @Test func roundTrips() {
    let links: [DeepLink] = [.chats, .chat(id: 3, message: 9), .meeting(id: "rec 1", tab: nil), .person(id: "p_1", tab: "notes"),
                             .note(path: "People/Анна Каренина.md"), .skill(name: "x.y", at: nil), .map(person: nil, meeting: "r"),
                             .inbox(id: "n1"), .favourites, .memory(), .memory(part: "details"), .memory(part: "cards"), .memory(part: "review/duplicate"), .settings(page: "storage"), .people(page: nil), .notes, .meetings,
                             .workspace(path: "research/c++ & notes #2 100%.md"), .note(path: "../../../home/node/.openclaw/workspace/a b.md")]
    for l in links { #expect(DeepLink(l.url) == l, "\(l.url)") }
  }
}

@Suite struct PrefsTests {
  func fresh() -> UserDefaults {
    let name = "suslik-tests-\(UUID().uuidString)"
    return UserDefaults(suiteName: name)!
  }

  @MainActor @Test func defaultsAndPersistence() {
    let d = fresh()
    let p = Prefs(defaults: d)
    #expect(p.notificationPreview && p.soundsInOpenChat && p.autoDownload == .always && p.readAloud.engine == .elevenLabs)
    p.notificationPreview = false
    p.autoDownload = .upTo(25)
    p.readAloud = ReadAloudChoice(engine: .system, voiceId: "v1", voiceName: "Sarah")
    let again = Prefs(defaults: d)
    #expect(!again.notificationPreview && again.autoDownload == .upTo(25))
    #expect(again.readAloud == ReadAloudChoice(engine: .system, voiceId: "v1", voiceName: "Sarah"))
  }

  @Test func autoDownloadLimits() {
    #expect(AutoDownload.always.allows(size: 900_000_000))
    #expect(!AutoDownload.never.allows(size: 10))
    #expect(AutoDownload.upTo(5).allows(size: 5 * 1_048_576))
    #expect(!AutoDownload.upTo(5).allows(size: 5 * 1_048_576 + 1))
    #expect(AutoDownload.upTo(5).allows(size: 0), "an unknown size counts as small")
    #expect(AutoDownload(stored: "upTo:10") == .upTo(10) && AutoDownload(stored: "junk") == .always && AutoDownload(stored: "never") == .never)
  }

  @Test func chosenVoiceFallsBackToTheServersDefault() {
    let info = TTSInfo(available: true, defaultVoice: "b", voices: [.init(id: "a", name: "A"), .init(id: "b", name: "B")],
                       limits: .init(perRequest: 1, perDay: 100), usedToday: 25)
    #expect(ReadAloudChoice(engine: .elevenLabs, voiceId: "a").voice(in: info) == "a")
    #expect(ReadAloudChoice(engine: .elevenLabs, voiceId: "gone").voice(in: info) == "b")
    #expect(ReadAloudChoice(engine: .elevenLabs).voice(in: info) == "b")
    #expect(info.usedFraction == 0.25)
  }
}

@Suite struct AccountModelTests {
  @Test func decodesServerShapes() throws {
    let devs = try JSONDecoder().decode([DeviceInfo].self, from: Data(#"[{"id":5,"name":"Pixel","method":"passkey","created_at":100,"last_seen_at":null,"current":false},{"id":6,"name":"Mac","created_at":1,"last_seen_at":9,"current":true}]"#.utf8))
    #expect(devs[0].lastSeenAt == nil && devs[0].method == "passkey" && devs[1].current && devs[1].lastSeenAt == 9)
    let pk = try JSONDecoder().decode(Passkey.self, from: Data(#"{"id":"abc","name":"Pixel","created_at":5}"#.utf8))
    #expect(pk.createdAt == 5)
    let s = try JSONDecoder().decode(ServerSettings.self, from: Data(#"{"telegramMirror":{"available":true,"enabled":false}}"#.utf8))
    #expect(s.telegramMirror.available && !s.telegramMirror.enabled)
    #expect(try JSONDecoder().decode(ServerSettings.self, from: Data("{}".utf8)).telegramMirror.available == false)
    let tts = try JSONDecoder().decode(TTSInfo.self, from: Data(#"{"available":true,"model":"m","defaultVoice":"v","voices":[{"id":"v","name":"Sarah","gender":"female","description":"Warm"}],"limits":{"perRequest":5000,"perDay":40000},"usedToday":1200}"#.utf8))
    #expect(tts.voices[0].description == "Warm" && tts.usedToday == 1200)
  }

  @Test func diagnosticsOnlyWhenChanged() {
    let d = Diagnostics(appVersionName: "0.1.5", appVersionCode: 5, model: "Mac · macOS 27.2", notificationsPermission: true,
                        notificationsEnabled: true, backgroundConnection: true, files: ["cacheBytes": .number(10)])
    var gate = DiagnosticsGate(resend: 100)
    let t0 = Date(timeIntervalSince1970: 1000)
    #expect(gate.due(d, now: t0))
    gate.sent(d, at: t0)
    #expect(!gate.due(d, now: t0.addingTimeInterval(50)))
    var changed = d; changed.notificationsEnabled = false
    #expect(gate.due(changed, now: t0.addingTimeInterval(50)))
    #expect(gate.due(d, now: t0.addingTimeInterval(100)))
    // Only fields the gateway keeps (src/diagnostics.js), with the flat `files` section.
    let obj = try? JSONSerialization.jsonObject(with: d.body) as? [String: Any]
    #expect(Set(obj?.keys.map { $0 } ?? []) == ["appVersionName", "appVersionCode", "model", "notificationsPermission", "notificationsEnabled",
                                                 "backgroundConnection", "pushActive", "files"])
  }
}

// feature: settings.diagnostics
/// The report each app collects goes through one sender: sent now from Settings, and on its own only when it changed.
@MainActor @Suite(.serialized) struct DiagnosticsSenderTests {
  @Test func sendNowThenOnlyWhenChanged() async throws {
    let backend = DemoBackend(wordDelay: 0)
    var d = Diagnostics(appVersionName: "1.0", appVersionCode: 1, model: "iPhone17,1 · iOS 26.2", notificationsPermission: true,
                        notificationsEnabled: true, backgroundConnection: false, files: ["platform": .string("iOS")])
    try await DiagnosticsSender.sendNow(d, to: backend)
    #expect(await backend.account.diagnostics == d)
    d.notificationsEnabled = false
    var collected = 0
    DiagnosticsSender.report(to: backend) { collected += 1; return d }
    for _ in 0..<50 where await backend.account.diagnostics != d { try await Task.sleep(for: .milliseconds(20)) }
    #expect(await backend.account.diagnostics == d, "a changed report goes out")
    #expect(collected == 1)
  }
}

// feature: auth.pair.show_code
/// Connect a Device in the demo shows a code another device could read, for an example server (the demo's is none).
@Suite struct DemoPairCodeTests {
  @Test func theDemoMintsAReadableCode() async throws {
    let code = try await DemoBackend(wordDelay: 0).mintPairCode()
    #expect(code.expires > Date())
    let link = try #require(PairLink(server: DemoBackend.pairServer, code: code.code))
    #expect(link.landingURL.absoluteString.hasPrefix("https://suslik.example.com/pair?code="))
  }
}

@MainActor @Suite struct DemoAccountTests {
  func store() -> Store {
    Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
  }

  @Test func devicesPasskeysAndMirror() async throws {
    let b = DemoBackend(wordDelay: 0)
    let devs = try await b.devices()
    #expect(devs.filter(\.current).count == 1 && devs.count == 3)
    try await b.revokeDevice(id: 27)
    #expect(try await b.devices().map(\.id) == [31, 12])
    await #expect(throws: GatewayError.self) { try await b.revokeDevice(id: 999) }
    try await b.removePasskey(id: "pk_pixel")
    #expect(try await b.passkeys().isEmpty)
    #expect(try await b.setTelegramMirror(false).telegramMirror.enabled == false)
    let info = try await b.ttsInfo()
    #expect(info.voices.count == 5 && info.limits.perDay == 40_000)
    let sample = try await b.ttsPreview(voice: info.defaultVoice)
    #expect(sample.prefix(4) == Data("RIFF".utf8))
    #expect(try await b.ttsInfo().usedToday > info.usedToday)
  }

  @Test func exportIsMarkdownOfTheChat() async throws {
    let e = try await DemoBackend(wordDelay: 0).exportChat(chatId: 101)
    #expect(e.filename.hasSuffix(".md") && e.markdown.hasPrefix("# Chat A, items and notes") && e.markdown.contains("def scale"))
  }

  @Test func forwardsSeveralMessagesInOrder() async throws {
    let s = store()
    await s.refresh()
    await s.open(101)
    let picked = Array(s.messages[101]!.prefix(2)).reversed()
    s.forward(Array(picked), to: [104, 101])
    for _ in 0..<10 where s.outbox.all.count > 0 { await s.flushOutbox() }
    await s.reload(104)
    let tail = s.messages[104]!.filter { !$0.fromBot }.suffix(2).map(\.text)
    #expect(tail.first == "Summarise where we are with the items.")
    #expect(tail.last?.hasPrefix("## Where it stands") == true)
    let c = await s.forwardToNewChat([s.messages[101]![0]])
    #expect(c != nil && s.outbox.all.allSatisfy { $0.chatId != c!.id || $0.text.hasPrefix("Summarise") })
  }

  @Test func markReadTellsTheNotifier() async {
    let s = store()
    await s.refresh()
    var read: [Int64] = []
    s.onChatRead = { read.append($0) }
    #expect(s.chat(103)?.unreadCount == 2)
    await s.markRead(chatId: 103)
    #expect(read == [103] && s.chat(103)?.unreadCount == 0)
    // Read on another device: the chat event with a newer lastReadId.
    var c = s.chat(101)!
    c.lastReadId = 99
    s.apply(.chat(c))
    #expect(read == [103, 101])
  }

  @Test func inboxEventReachesTheSectionAndTheNotifier() async throws {
    let s = store()
    var got: [String] = []
    s.onInbox = { got.append("section " + $0) }
    s.onInboxNotify = { got.append("notify " + $0) }
    s.apply(.inbox("n1"))
    #expect(got == ["section n1", "notify n1"])
  }
}
