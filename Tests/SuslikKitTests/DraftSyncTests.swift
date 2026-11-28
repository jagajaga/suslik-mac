import Foundation
import Testing
@testable import SuslikKit

/// Unsent drafts: the server's, on every device at once (owner, 2026-11-18: "make unsent message also shared between
/// devices"). Two stores on one demo server stand for the Mac and the phone.
@MainActor @Suite(.serialized) struct DraftSyncTests {
  func device(_ backend: DemoBackend, drafts: Drafts = Drafts(url: nil), clock: DraftClock = DraftClock(url: nil)) -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    s.drafts = drafts
    s.draftClock = clock
    return s
  }

  func pair(_ backend: DemoBackend = DemoBackend(wordDelay: 0)) async -> (DemoBackend, Store, Store) {
    let mac = device(backend), phone = device(backend)
    for s in [mac, phone] { s.start(); await s.refresh() }
    // Live, and the drafts snapshot that follows `hello` taken (it sends whatever waits at once).
    await until("both live, drafts snapshot taken") { mac.live && phone.live && mac.draftClock.migrated && phone.draftClock.migrated }
    return (backend, mac, phone)
  }

  func tmp(_ name: String) -> URL { FileManager.default.temporaryDirectory.appendingPathComponent("\(name)-\(UUID().uuidString).json") }

  @Test func whatIsTypedOnThePhoneIsOnTheMacWithinASecondWithMentionsAndReply() async {
    let (_, mac, phone) = await pair()
    await phone.open(104)
    guard let target = phone.messages[104]?.last(where: { $0.id > 0 }) else { Issue.record("no message"); return }
    let text = "ask @Greg Smith about it"
    let greg = Mention(ref: "person:p_1", label: "Greg Smith", offset: 4, length: 11)
    // Within a second: the typing pause (half a second) is the only wait between his key and the Mac, which hears it
    // over its live stream (nothing here refreshes). Counted, not timed: a busy Mac takes longer to run it.
    let pauses = Pauses()
    phone.draftPause = { s in pauses.add(s); try? await Task.sleep(nanoseconds: UInt64(s * 1_000_000_000)) }
    let start = Date()
    phone.drafts.set(ChatDraft(text: text, replyTo: target.id, replyQuote: "sample", mentions: [greg]), for: 104)
    await until("the draft on the Mac") { mac.drafts[104]?.text == text }
    let elapsed = Date().timeIntervalSince(start)
    #expect(pauses.all == [Store.draftDelay] && Store.draftDelay < 1, "one typing pause, then on the Mac: \(pauses.all)")
    #expect(elapsed >= 0.4, "sent after the typing pause (about half a second), not on every key (\(elapsed) s)")
    let d = mac.drafts[104]
    #expect(d?.mentions?.map(\.ref) == ["person:p_1"])
    #expect(d?.mentions?.first?.offset == 4 && d?.mentions?.first?.length == 11)
    #expect(d?.replyTo == target.id && d?.replyQuote == "sample")
    #expect(mac.draftArrivals[104] == 1, "an open composer is told")
    #expect(mac.listDraft(104)?.preview == text, "the chat list shows Draft: …")
    mac.stop(); phone.stop()
  }

  @Test func pendingCommentsAreOneListOnBothDevices() async {
    let (_, mac, phone) = await pair()
    let c = TextComment(chatId: 103, messageId: 1, quote: "the sample can start", text: "when exactly?", messageDate: 1_700_000_000, fromBot: true)
    phone.addComment(c)
    await until { mac.comments[103]?.count == 1 }
    #expect(mac.comments[103]?.first?.id == c.id)
    #expect(mac.comments[103]?.first?.quote == "the sample can start" && mac.comments[103]?.first?.text == "when exactly?")
    #expect(mac.comments[103]?.first?.fromBot == true)
    #expect(mac.listDraft(103)?.preview == "when exactly?", "a comment alone is a draft in the list")
    guard let held = mac.comments[103]?.first else { return }
    mac.removeComment(held)
    await until { phone.comments[103] == nil }
    #expect(phone.comments[103] == nil, "removed on the Mac, gone on the phone")
    mac.stop(); phone.stop()
  }

  @Test func sendingOnEitherDeviceClearsTheDraftEverywhere() async {
    let (_, mac, phone) = await pair()
    phone.drafts.set(ChatDraft(text: "half a thought"), for: 102)
    await until { mac.drafts[102] != nil }
    #expect(mac.drafts[102]?.text == "half a thought")
    mac.send(chatId: 102, text: "the whole thought")
    await until { phone.drafts[102] == nil }
    #expect(phone.drafts[102] == nil, "the phone's composer is empty after the Mac sent")
    mac.stop(); phone.stop()
  }

  @Test func clearingTheFieldClearsItEverywhere() async {
    let (_, mac, phone) = await pair()
    mac.drafts.set(ChatDraft(text: "never mind"), for: 102)
    await until { phone.drafts[102] != nil }
    mac.drafts.set(ChatDraft(), for: 102)
    await until { phone.drafts[102] == nil }
    #expect(phone.drafts[102] == nil)
    #expect(phone.listDraft(102) == nil)
    mac.stop(); phone.stop()
  }

  @Test func whatHeIsTypingIsNeverOverwrittenAndWinsEverywhere() async {
    let (_, mac, phone) = await pair()
    mac.composerFocused(105, true)
    mac.drafts.set(ChatDraft(text: "I am typing this"), for: 105)
    // The phone's edit is newer, but he is typing on the Mac right now.
    phone.drafts.set(ChatDraft(text: "from the phone"), for: 105)
    phone.flushDraft(105)
    await until { phone.drafts[105]?.text == "I am typing this" }
    #expect(mac.drafts[105]?.text == "I am typing this", "the Mac keeps his words")
    #expect(phone.drafts[105]?.text == "I am typing this", "and they win on the phone too")
    #expect(mac.draftArrivals[105] == nil, "the Mac's composer was never replaced")
    mac.stop(); phone.stop()
  }

  @Test func anIdleComposerTakesTheOtherDevicesDraft() async {
    let (_, mac, phone) = await pair()
    mac.composerFocused(105, true)
    mac.drafts.set(ChatDraft(text: "old words"), for: 105)
    mac.flushDraft(105)
    await until { phone.drafts[105]?.text == "old words" }
    // He stopped typing on the Mac a while ago (the field still has the keyboard).
    mac.lastLocalEdit[105] = Date().addingTimeInterval(-(Store.busyFor + 1))
    phone.drafts.set(ChatDraft(text: "newer, from the phone"), for: 105)
    await until { mac.drafts[105]?.text == "newer, from the phone" }
    #expect(mac.drafts[105]?.text == "newer, from the phone")
    #expect(mac.draftArrivals[105] == 1)
    // Without the keyboard it is taken at once, however recent the last key.
    mac.composerFocused(105, false)
    mac.drafts.set(ChatDraft(text: "typed and left"), for: 105)
    mac.flushDraft(105)
    await until { phone.drafts[105]?.text == "typed and left" }
    phone.drafts.set(ChatDraft(text: "the phone again"), for: 105)
    await until { mac.drafts[105]?.text == "the phone again" }
    #expect(mac.drafts[105]?.text == "the phone again")
    mac.stop(); phone.stop()
  }

  @Test func offlineEditsWaitOnDiskAndGoOutWhenTheServerIsBack() async {
    let url = tmp("draft-sync")
    let (backend, mac, phone) = await pair()
    mac.draftClock = DraftClock(url: url)
    await backend.setUnreachable(true)
    mac.drafts.set(ChatDraft(text: "written on the plane"), for: 106)
    mac.flushDraft(106)
    await mac.pushDraft(106)  // a try while offline: it waits
    #expect(DraftClock(url: url).pending.map(\.chatId) == [106], "kept on disk across a restart")
    #expect(phone.drafts[106] == nil)
    await backend.setUnreachable(false)
    await mac.sendPendingDrafts()
    #expect(mac.draftClock.pending.isEmpty)
    await until { phone.drafts[106] != nil }
    #expect(phone.drafts[106]?.text == "written on the plane", "the phone has it once the Mac is back")
    mac.stop(); phone.stop()
  }

  @Test func aNewerDraftFromTheOtherDeviceBeatsAnOlderOneQueuedOffline() async {
    let (backend, mac, phone) = await pair()
    await backend.setUnreachable(true)
    mac.drafts.set(ChatDraft(text: "older, offline"), for: 107)
    mac.flushDraft(107)
    await mac.pushDraft(107)  // a try while offline: it waits
    #expect(mac.draftClock[107]?.pending == true)
    // The Mac hears nothing while offline; meanwhile the phone writes a newer draft.
    mac.stop()
    await until("the Mac's live stream closed") { !mac.live }
    _ = await backend.otherDeviceDraft(RemoteDraft(chatId: 107, text: "newer, on the phone", updatedAt: DemoBackend.nowMs))
    await until { phone.drafts[107] != nil }
    #expect(mac.drafts[107]?.text == "older, offline", "the Mac did not hear it")
    // Back online: its queued draft is older; the server answers with the newer one, which the Mac takes.
    await backend.setUnreachable(false)
    await mac.sendPendingDrafts()
    await until { mac.drafts[107]?.text == "newer, on the phone" }
    #expect(mac.drafts[107]?.text == "newer, on the phone", "the server's newer draft replaces the older one here")
    #expect(phone.drafts[107]?.text == "newer, on the phone")
    mac.stop(); phone.stop()
  }

  @Test func draftsFromBeforeSyncAreUploadedOnceUnlessTheServerHasANewerOne() async throws {
    let backend = DemoBackend(wordDelay: 0)
    // The Mac's drafts.json from before sync: two drafts, written an hour ago.
    let file = tmp("drafts")
    let old = Drafts(url: file)
    old.set(ChatDraft(text: "kept from before"), for: 102)
    old.set(ChatDraft(text: "older than the phone's"), for: 103)
    let hourAgo = Date().addingTimeInterval(-3600)
    try FileManager.default.setAttributes([.modificationDate: hourAgo], ofItemAtPath: file.path)
    _ = await backend.otherDeviceDraft(RemoteDraft(chatId: 103, text: "the phone's, newer", updatedAt: DemoBackend.nowMs - 60_000))
    let phone = device(backend)
    let mac = device(backend, drafts: Drafts(url: file), clock: DraftClock(url: tmp("clock")))
    for s in [mac, phone] { s.start(); await s.refresh() }
    await until { phone.drafts[102] != nil && mac.drafts[103]?.text == "the phone's, newer" }
    #expect(phone.drafts[102]?.text == "kept from before", "uploaded: the server had none")
    #expect(mac.drafts[103]?.text == "the phone's, newer", "the server's newer draft wins over the older local one")
    #expect(mac.draftClock.migrated)
    #expect((try await backend.drafts()).first { $0.chatId == 102 }?.updatedAt ?? 0 <= Int64(hourAgo.timeIntervalSince1970 * 1000) + 1000,
            "with the time it was written, not now")
    mac.stop(); phone.stop()
  }

  @Test func aStaleDraftArrivingLateNeverUndoesANewerOne() async {
    let (_, mac, phone) = await pair()
    mac.drafts.set(ChatDraft(text: "the newer words"), for: 104)
    mac.flushDraft(104)
    await until { phone.drafts[104]?.text == "the newer words" && mac.draftClock[104]?.pending == false }
    guard let at = mac.draftClock[104]?.at else { Issue.record("no clock"); return }
    // An older version of the draft, late (a slow connection, an old snapshot).
    mac.apply(.draft(RemoteDraft(chatId: 104, text: "the older words", updatedAt: at - 1000)))
    mac.apply(.drafts([RemoteDraft(chatId: 104, empty: true, updatedAt: at - 500)]))
    #expect(mac.drafts[104]?.text == "the newer words")
    #expect(mac.draftArrivals[104] == nil)
    mac.stop(); phone.stop()
  }

  @Test func aDeletedChatTakesItsDraftAlong() async {
    let (_, mac, phone) = await pair()
    phone.drafts.set(ChatDraft(text: "x"), for: 108)
    await until { mac.drafts[108] != nil }
    mac.apply(.chatDeleted(108))
    #expect(mac.drafts[108] == nil && mac.draftClock[108] == nil)
    mac.stop(); phone.stop()
  }

  @Test func testStoresNeverTouchTheOwnersCommentsFile() {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    #expect(s.comments.isEmpty, "nothing read from Application Support")
    let url = tmp("comments")
    s.useComments(url: url)
    s.addComment(TextComment(chatId: 101, messageId: 1, quote: "q", text: "t", messageDate: 0, fromBot: true))
    let again = Store(session: s.session, backend: s.backend, outbox: Outbox(url: nil))
    again.useComments(url: url)
    #expect(again.comments[101]?.count == 1, "the app's file keeps them across a restart")
  }

  @Test func eventsAndBodiesAreTheGatewaysShape() throws {
    let ev = LiveEvent.decode(Data(#"""
    {"type":"draft","draft":{"chatId":104,"text":"ask @Greg","mentions":[{"type":"person","ref":"person:p_1","label":"Greg","offset":4,"length":5,"deepLink":"suslik://person/p_1"}],
     "replyTo":{"messageId":7,"quote":"sample"},"comments":[{"id":"k1","messageId":7,"quote":"q","text":"t","start":0,"end":1,"fromBot":false}],
     "attachments":[{"name":"plan.pdf","size":12}],"empty":false,"updatedAt":1700000000123,"deviceId":3,"device":"Pixel"}}
    """#.utf8))
    guard case .draft(let d)? = ev else { Issue.record("not a draft event: \(String(describing: ev))"); return }
    #expect(d.chatId == 104 && d.text == "ask @Greg" && d.mentions.first?.ref == "person:p_1" && d.replyTo == ReplyTo(messageId: 7, quote: "sample"))
    #expect(d.comments.first?.start == 0 && d.comments.first?.end == 1 && d.attachments.first?.name == "plan.pdf" && d.updatedAt == 1_700_000_000_123)
    #expect(d.device == "Pixel" && !d.empty)
    let snap = LiveEvent.decode(Data(#"{"type":"drafts","drafts":[{"chatId":1,"text":"","empty":true,"updatedAt":5}]}"#.utf8))
    guard case .drafts(let list)? = snap else { Issue.record("not a snapshot"); return }
    #expect(list.count == 1 && list[0].empty && list[0].updatedAt == 5)
    let body = DraftBody(text: "ask @Greg", mentions: [Mention(ref: "person:p_1", label: "Greg", offset: 4, length: 5, deepLink: "x")],
                         replyTo: ReplyTo(messageId: 7, quote: "sample"), comments: [d.comments[0]]).json
    let m = (body["mentions"] as? [[String: Any]])?.first
    #expect(m?["ref"] as? String == "person:p_1" && m?["deepLink"] == nil, "mentions as a send's")
    #expect((body["replyTo"] as? [String: Any])?["quote"] as? String == "sample")
    #expect((body["comments"] as? [[String: Any]])?.first?["start"] as? Int == 0)
  }
}

/// The typing pauses a store waited, in seconds.
final class Pauses: @unchecked Sendable {
  private let lock = NSLock()
  private var list: [TimeInterval] = []
  func add(_ s: TimeInterval) { lock.withLock { list.append(s) } }
  var all: [TimeInterval] { lock.withLock { list } }
}
