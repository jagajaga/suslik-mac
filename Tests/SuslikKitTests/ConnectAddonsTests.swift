import Foundation
import Testing
@testable import SuslikKit

/// His add-ons (feature: connect.list): `addon` of a connector and of an approval sheet read as the server shapes them
/// (an older server's rows unchanged), which section a row goes to, the row's next-run words, Approve only once the
/// server's check passed, and the signed changes (roll back only with an earlier version) as the demo server takes them.
@MainActor @Suite struct ConnectAddonsTests {
  static let digestA = String(repeating: "a", count: 64)

  static let answer = #"""
  {"connections":[],"busy":null,"more":{
    "connectors":[
      {"id":"my-weather","title":"Weather","kind":"form","state":"connected","source":"custom","on":true,"digest":"abc"},
      {"id":"my-slack-backup","title":"Slack text backup","kind":"form","state":"connected","detail":"Saved 1,240 messages.","source":"custom",
       "on":true,"digest":"\#(String(repeating: "b", count: 64))",
       "addon":{"schedule":"Every day at 03:00","reads":["Your Slack messages, read only."],"writes":["Notes in Add-ons/Slack/."],
                "reach":["Nothing on the internet."],"gets":["No keys or passwords."],"recipe":null,
                "lastRun":{"at":1795000000,"ok":true,"did":"Saved 1,240 messages.","why":""},"lastOk":1795000000,"nextRun":1795086400,
                "previous":{"digest":"\#(String(repeating: "a", count: 64))"},"folder":"Add-ons/Slack","tests":5}},
      {"id":"my-bank-mail","title":"Bank mail","kind":"form","state":"failed","detail":"Too large.","source":"custom","on":true,
       "addon":{"schedule":"Every 6 hours","reads":["A copy of Gmail/."],"lastRun":{"at":1795000000,"ok":false,"did":"","why":"Too large."},
                "nextRun":null,"previous":{"digest":"not hex"},"folder":null,"tests":null,"setup":"Finish setting up: sign in"}}
    ],
    "custom":[],"customAvailable":true,
    "proposals":[{"id":"p1","title":"Garmin week","state":"new","at":1795000000,"kind":"addon"},{"id":"air","title":"Air","state":"new","at":1}]}}
  """#

  @Test func readsAddonsAsTheServerShapesThem() throws {
    let more = try #require(try Connections.parse(Data(Self.answer.utf8)).more)
    let slack = try #require(more["my-slack-backup"]?.addon)
    #expect(slack.schedule == "Every day at 03:00" && slack.reads == ["Your Slack messages, read only."] && slack.writes == ["Notes in Add-ons/Slack/."])
    #expect(slack.reach == ["Nothing on the internet."] && slack.gets == ["No keys or passwords."] && slack.recipe == nil)
    #expect(slack.lastRun == .init(at: 1_795_000_000, ok: true, did: "Saved 1,240 messages.") && slack.nextRun == 1_795_086_400)
    #expect(slack.previous == Self.digestA && slack.folder == "Add-ons/Slack" && slack.tests == 5 && slack.setup == nil)
    let bank = try #require(more["my-bank-mail"]?.addon)
    #expect(bank.lastRun?.ok == false && bank.lastRun?.why == "Too large." && bank.nextRun == nil)
    #expect(bank.previous == nil, "only a 64-hex digest is something to roll back to")
    #expect(bank.folder == nil && bank.tests == nil && bank.setup == "Finish setting up: sign in")
    // Each goes to its section: his add-ons apart, his own connector and the catalogue's where they were.
    #expect(more.addons.map(\.id) == ["my-slack-backup", "my-bank-mail"] && more.hasAddons)
    #expect(more.touched.map(\.id) == ["my-weather"] && more.own.map(\.id) == ["my-weather"])
    #expect(more.addonProposals.map(\.id) == ["p1"] && more.proposals.map(\.addon) == [true, false])
  }

  /// An older server sends no `addon`: the same rows stay in "Your Connectors", and nothing draws "Your Add-ons".
  @Test func anOlderServerIsUnchanged() throws {
    let old = Self.answer.replacingOccurrences(of: "\"addon\":{", with: "\"addonX\":{").replacingOccurrences(of: ",\"kind\":\"addon\"", with: "")
    let more = try #require(try Connections.parse(Data(old.utf8)).more)
    #expect(more.addons.isEmpty && more.addonProposals.isEmpty && !more.hasAddons)
    #expect(more.touched.map(\.id) == ["my-weather", "my-slack-backup", "my-bank-mail"] && more.own.count == 3)
    let p = try ConnectorProposal.parse(Data(#"{"id":"p1","digest":"d","title":"T","summary":{"lines":["x"]}}"#.utf8))
    #expect(p.addon == nil)
  }

  @Test func readsTheApprovalSheetsAddon() throws {
    let j = #"""
    {"id":"p1","digest":"d1","title":"Garmin week","summary":{"lines":["x"]},"definition":"{}",
     "addon":{"when":"Mondays at 08:00","reads":["A copy of Garmin/."],"writes":["Messages."],"reach":["Nothing."],"gets":["No keys."],
              "cant":"It can't.","params":[],"changes":["It may now write notes."],"recipe":null,
              "proof":{"state":"passed","tests":{"passed":4,"failed":0,"failure":""},
                       "dryRun":{"ok":true,"did":"Would send.","files":["a","b","c","d","e","f"],"count":9,"messages":1,"why":"","sample":"","message":"Hi"}},
              "code":"line1\nline2","tests":"t","previousCode":"line1\nold","samples":{"vault.json":"{}","slack.json":"[]","other":3}}}
    """#
    let p = try ConnectorProposal.parse(Data(j.utf8))
    let a = try #require(p.addon)
    #expect(a.when == "Mondays at 08:00" && a.reads == ["A copy of Garmin/."] && a.cant == "It can't." && a.changes == ["It may now write notes."])
    let proof = try #require(a.proof)
    #expect(proof.state == .passed && proof.passed == 4 && proof.trial.did == "Would send." && proof.trial.message == "Hi")
    #expect(proof.trial.files == ["a", "b", "c", "d", "e"] && proof.moreFiles == 4, "five files at most, and how many more")
    #expect(a.samples.map(\.name) == ["slack.json", "vault.json"], "text samples only, in name order")
    #expect(a.codeChanges == "  line1\n+ line2\n- old")
    #expect(a.approvable)
  }

  @Test func approveOnlyOnceTheCheckPassed() {
    #expect(AddonReview(proof: .init(state: .passed)).approvable)
    #expect(!AddonReview(proof: .init(state: .checking)).approvable && AddonReview(proof: .init(state: .checking)).checking)
    #expect(!AddonReview(proof: .init(state: .failed)).approvable)
    #expect(AddonReview(recipe: "backup-copy").approvable, "a recipe of Suslik's has nothing of the assistant's to check")
    #expect(!AddonReview().approvable, "code of its own, not checked yet")
    #expect(AddonReview.Proof(state: .failed, failure: "", trial: .init(why: "trial")).why == "trial")
    #expect(AddonReview.Proof(state: .failed, failure: "test", trial: .init(why: "trial")).why == "test")
  }

  /// "Next 03:00" within a day, "Next Mon 08:00" further off; nothing while paused or when it does not say; a recipe
  /// its schedule.
  @Test func theRowSaysWhenItRunsNext() {
    let zone = TimeZone(identifier: "Europe/Berlin")!, locale = Locale(identifier: "en_GB")
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = zone
    // Sunday 7 Dec 2026, 10:00 in Berlin.
    let now = cal.date(from: DateComponents(year: 2026, month: 12, day: 7, hour: 10))!
    let tomorrow3 = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 3))!.timeIntervalSince1970
    let later = cal.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 8))!.timeIntervalSince1970
    #expect(Addon.next(tomorrow3, now: now, locale: locale, zone: zone) == "Next 03:00")
    #expect(Addon.next(later, now: now, locale: locale, zone: zone) == "Next Mon 08:00")
    #expect(Addon.next(nil, now: now) == nil)
    var c = MoreConnector(id: "a", title: "A", state: .connected, source: .custom, on: true, addon: Addon(schedule: "Every day at 03:00", nextRun: tomorrow3))
    #expect(c.addonTrailing(now: now, locale: locale, zone: zone) == "Next 03:00" && !c.paused)
    c.on = false
    #expect(c.addonTrailing(now: now, locale: locale, zone: zone) == nil && c.paused, "paused: nothing")
    c.on = true; c.state = .off
    #expect(c.addonTrailing(now: now, locale: locale, zone: zone) == nil && c.paused)
    let recipe = MoreConnector(id: "r", title: "R", state: .connected, on: true, addon: Addon(schedule: "After the nightly backup", recipe: "backup-copy"))
    #expect(recipe.addonTrailing(now: now) == "After the nightly backup")
    #expect(MoreConnector(id: "x", title: "X", state: .connected).addonTrailing() == nil && !MoreConnector(id: "x", title: "X", state: .off).paused)
  }

  /// Roll back is `addon.rollback {id, digest}` with the earlier version's digest, signed; none without one. Remove keeps
  /// its notes; Resume signs what is installed.
  @Test func theSignedChanges() throws {
    let c = MoreConnector(id: "my-slack-backup", title: "Slack text backup", state: .connected, source: .custom, on: true, digest: "cur",
                          addon: Addon(schedule: "x", previous: Self.digestA))
    let r = try #require(ConnectorChanges.rollback(c))
    #expect(r.op == "addon.rollback" && r.args.count == 2 && r.args["id"] as? String == "my-slack-backup" && r.args["digest"] as? String == Self.digestA)
    #expect(r.secret == nil && SecretsOps.all.contains("addon.rollback") && SecretsOps.needsSignature("addon.rollback"))
    var none = c
    none.addon?.previous = nil
    #expect(ConnectorChanges.rollback(none) == nil)
    let rm = ConnectorChanges.remove(c)
    #expect(rm.op == "connector.delete" && rm.args["data"] as? String == "keep" && rm.args["id"] as? String == "my-slack-backup")
    let on = ConnectorChanges.resume(c)
    #expect(on.op == "connector.on" && on.args["digest"] as? String == "cur")
    #expect(Facet.of("addon") == .addon)
  }

  @Test func aLineDiff() {
    #expect(AddonReview.lineDiff(old: "a\nb\nc", new: "a\nc\nd") == "  a\n- b\n  c\n+ d")
    #expect(AddonReview.lineDiff(old: "", new: "x") == "+ x\n- ")
    #expect(AddonReview(code: "x").codeChanges == nil, "a new add-on has nothing to compare")
  }

  /// The demo: two add-ons and a proposal; the proposal being checked can't be approved until its check passes (the
  /// sheet reads it again); paused, resumed, rolled back once (then there is nothing to roll back to), removed.
  @Test func theDemoRunsAddons() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    let more = try #require(m.list?.more)
    // (and the two copies of the backup, BackupCopiesTests)
    #expect(more.addons.map(\.id) == ["my-slack-backup", "my-bank-mail", "my-copy-dropbox", "my-copy-drive"] && more.addonProposals.map(\.title) == ["Garmin week"])
    #expect(more["my-bank-mail"]?.state == .failed && more["my-bank-mail"]?.addon?.lastRun?.ok == false)
    #expect(more["my-slack-backup"]?.addon?.previous == Self.digestA && more["my-slack-backup"]?.addon?.tests == 5)
    let changes = ConnectorChanges(secrets: SecretsModel(backend: demo, signer: TestSigner(), pollEvery: 0.02, pollFor: 0.2), demoSetUpCode: DemoSecrets.code)
    // Checking: Approve waits; read again until it passed.
    await demo.showMoreConnector("p00000000000000a1", "checking")
    let a = ConnectorApproval(id: "p00000000000000a1", connections: m, changes: changes)
    await a.load()
    #expect(a.proposal?.addon?.checking == true && !a.canApprove(token: ""))
    #expect(await !changes.send(ConnectorChanges.approve(try #require(a.proposal), secret: nil)), "the server refuses an early approve")
    await a.watchProof(every: 0.01, limit: 5)
    #expect(a.proposal?.addon?.proof?.state == .passed && a.canApprove(token: ""))
    #expect(a.proposal?.addon?.proof?.passed == 4 && a.proposal?.addon?.code?.contains("def run(ctx)") == true)
    #expect(await a.approve(token: ""))
    #expect(m.connector("p00000000000000a1")?.addon?.schedule.hasPrefix("Every Monday at ") == true && m.list?.more?.addonProposals.isEmpty == true)
    // Failed: Approve stays off.
    await demo.showMoreConnector("", "reset")
    await demo.showMoreConnector("p00000000000000a1", "failed")
    await a.load()
    #expect(a.proposal?.addon?.proof?.state == .failed && !a.canApprove(token: "") && a.proposal?.addon?.proof?.why.isEmpty == false)
    // Pause (unsigned), resume (signed).
    await m.load()
    await m.switchOff("my-slack-backup")
    #expect(m.connector("my-slack-backup")?.paused == true && m.connector("my-slack-backup")?.addonTrailing() == nil)
    #expect(await changes.send(ConnectorChanges.resume(try #require(m.connector("my-slack-backup")))))
    await m.load()
    #expect(m.connector("my-slack-backup")?.paused == false && m.connector("my-slack-backup")?.state == .connected)
    // Rolled back once; then nothing to roll back to.
    let slack = try #require(m.connector("my-slack-backup"))
    #expect(await changes.send(try #require(ConnectorChanges.rollback(slack))))
    await m.load()
    #expect(m.connector("my-slack-backup")?.addon?.previous == nil && m.connector("my-slack-backup")?.digest == Self.digestA)
    #expect(await !changes.send(try #require(ConnectorChanges.rollback(slack))), "no earlier version any more")
    // Removed.
    #expect(await changes.send(ConnectorChanges.remove(try #require(m.connector("my-bank-mail")))))
    await m.load()
    #expect(m.connector("my-bank-mail") == nil && m.list?.more?.addons.filter { !$0.isBackupCopy }.map(\.id) == ["my-slack-backup"])
  }

  /// The schedule is said in his own zone and clock format, from the server's parts; its words when it sends none.
  @Test func theScheduleIsSaidInHisOwnTimeFormat() {
    let zone = TimeZone(identifier: "Europe/Berlin")!
    var cal = Calendar(identifier: .gregorian)
    cal.timeZone = zone
    let us = Locale(identifier: "en_US"), gb = Locale(identifier: "en_GB")
    let at = cal.date(from: DateComponents(year: 2026, month: 12, day: 8, hour: 3))!.timeIntervalSince1970
    let daily = J(["kind": "daily", "at": at])
    #expect(Addon.words(daily, calendar: cal, locale: us)?.replacingOccurrences(of: "\u{00A0}", with: " ") == "Daily at 3:00 AM")
    #expect(Addon.words(daily, calendar: cal, locale: gb) == "Daily at 03:00")
    let weekly = J(["kind": "weekly", "at": at, "days": ["mon"]])
    #expect(Addon.words(weekly, calendar: cal, locale: gb) == "Every Monday at 03:00")
    #expect(Addon.words(J(["kind": "every", "minutes": 360]), calendar: cal, locale: gb) == "Every 6 hours")
    #expect(Addon.words(J(["kind": "after"])) == nil)
    #expect(Addon.words(J(NSNull())) == nil)
  }
}

// feature: addons.create_chat
/// "Add your add-on": the chat the server names in its answer (as a string or a number), the demo server's new chat
/// greeted by Suslik and in the chat list, a new chat on each press, and the server's words when it refuses.
@MainActor @Suite struct AddonChatTests {
  @Test func readsTheChatTheServerMade() {
    #expect(AddonChat.chatId(Data(#"{"chatId":"321"}"#.utf8)) == 321)
    #expect(AddonChat.chatId(Data(#"{"chatId":321}"#.utf8)) == 321)
    #expect(AddonChat.chatId(Data(#"{}"#.utf8)) == nil)
    #expect(AddonChat.chatId(Data(#"{"chatId":"abc"}"#.utf8)) == nil)
    #expect(AddonChat.chatId(Data(#"{"chatId":true}"#.utf8)) == nil)
    #expect(AddonChat.chatId(Data("not json".utf8)) == nil)
  }

  @Test func theDemoServerMakesAGreetedChat() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: demo, outbox: Outbox(url: nil))
    await s.refresh()
    let id = try await demo.createAddonChat()
    await s.knowChat(id)
    #expect(s.chat(id)?.title == DemoBackend.addonChatTitle, "in the list when it opens")
    let first = try await demo.messages(chatId: id, before: nil, limit: 10).messages
    #expect(first.map(\.text) == [DemoBackend.addonGreeting] && first.first?.role == "assistant", "Suslik greets him; the app writes nothing")
    let again = try await demo.createAddonChat()
    #expect(again != id, "each press is a new chat")
  }

  @Test func aRefusalIsTheServersWords() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.setUnreachable(true)
    await #expect(throws: GatewayError.self) { try await demo.createAddonChat() }
    #expect(PlainReason.of(GatewayError(status: 503, message: "Add-ons are turned off on this server.")) == "Add-ons are turned off on this server.")
  }
}
