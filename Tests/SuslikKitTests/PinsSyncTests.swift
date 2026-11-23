import Foundation
import Testing
@testable import SuslikKit

/// Pins (in their order) and favourites: the server's, on every device at once (owner, 2026-11-17: "pins and favourites
/// must be synced between devices"). Two stores on one demo server stand for the Mac and the phone.
@MainActor @Suite struct PinsSyncTests {
  func device(_ backend: DemoBackend, changes: PendingChanges = PendingChanges(url: nil)) -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    s.changes = changes
    return s
  }

  func until(_ ok: @MainActor () -> Bool) async {
    for _ in 0..<100 where !ok() { try? await Task.sleep(nanoseconds: 10_000_000) }
  }

  /// Both devices live (their event streams open) with the chat list.
  func pair() async -> (DemoBackend, Store, Store) {
    let backend = DemoBackend(wordDelay: 0)
    let mac = device(backend), phone = device(backend)
    for s in [mac, phone] { s.start(); await s.refresh() }
    await until { mac.live && phone.live }
    return (backend, mac, phone)
  }

  func pinnedIds(_ s: Store) -> [Int64] { s.chats.filter(\.pinned).map(\.id) }

  @Test func aPinOnThePhoneReSortsTheMacWithinASecond() async {
    let (_, mac, phone) = await pair()
    #expect(pinnedIds(mac) == [101])
    let start = Date()
    await phone.setPinned(104, true)
    await until { pinnedIds(mac) == [104, 101] }
    #expect(pinnedIds(mac) == [104, 101], "a new pin goes on top, on the other device too")
    #expect(Date().timeIntervalSince(start) < 1)
    #expect(mac.chats.prefix(2).map(\.id) == [104, 101], "the pinned chats lead the list")
    #expect(mac.chat(101)?.pinOrder == 2)
    await mac.setPinned(104, false)
    await until { pinnedIds(phone) == [101] }
    #expect(pinnedIds(phone) == [101], "an unpin reaches the phone")
    mac.stop(); phone.stop()
  }

  @Test func pinnedChatsFollowTheServersOrderNotTheirActivity() async {
    let (_, mac, _) = await pair()
    mac.apply(.pins([110, 101]))
    #expect(pinnedIds(mac) == [110, 101], "Sample budget is older than Chat A but pinned above it")
    mac.apply(.pins([101, 110]))
    #expect(pinnedIds(mac) == [101, 110])
    mac.apply(.pins([]))
    #expect(pinnedIds(mac).isEmpty)
    mac.stop()
  }

  @Test func aStarOnTheMacAppearsInThePhonesFavouritesAtOnce() async {
    let (_, mac, phone) = await pair()
    await mac.open(102); await phone.loadFavourites()
    let before = phone.favourites.count
    guard let m = mac.messages[102]?.last(where: { $0.id > 0 && !$0.favourite }) else { Issue.record("no message"); return }
    let start = Date()
    await mac.setFavourite(m, true)
    await until { phone.favourites.contains { $0.chatId == 102 && $0.message.id == m.id } }
    #expect(phone.favourites.first?.message.id == m.id, "newest star first, without reopening Favourites")
    #expect(phone.favourites.count == before + 1)
    #expect(Date().timeIntervalSince(start) < 1)
    #expect(mac.favourites.first?.message.id == m.id, "and in the Mac's own list at once")
    await phone.setFavourite(m, false)
    await until { !mac.favourites.contains { $0.message.id == m.id && $0.chatId == 102 } }
    #expect(!mac.favourites.contains { $0.message.id == m.id && $0.chatId == 102 }, "an unstar reaches the Mac")
    #expect(mac.messages[102]?.first { $0.id == m.id }?.favourite == false, "the message's star goes too")
    mac.stop(); phone.stop()
  }

  @Test func offlineChangesWaitOnDiskAndGoOutWhenTheServerIsBack() async throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("pins-\(UUID().uuidString).json")
    let (backend, mac, phone) = await pair()
    await mac.open(103)
    guard let m = mac.messages[103]?.last(where: { $0.id > 0 && !$0.favourite }) else { Issue.record("no message"); return }
    mac.changes = PendingChanges(url: url)
    await backend.setUnreachable(true)
    await mac.setPinned(103, true)
    await mac.setFavourite(m, true)
    #expect(pinnedIds(mac).first == 103, "shown at once")
    #expect(mac.favourites.first?.message.id == m.id)
    #expect(mac.lastError == nil, "no error for a change that only waits")
    #expect(PendingChanges(url: url).all.map(\.key) == ["pin:103", "star:103:\(m.id)"], "kept on disk across a restart")
    // A list from the server meanwhile does not take the waiting pin away.
    mac.apply(.pins([101]))
    #expect(pinnedIds(mac).first == 103)
    await backend.setUnreachable(false)
    await mac.sendPendingChanges()
    #expect(mac.changes.all.isEmpty)
    await until { pinnedIds(phone).first == 103 && phone.favourites.contains { $0.message.id == m.id && $0.chatId == 103 } }
    #expect(pinnedIds(phone) == [103, 101], "the phone has them once the Mac is back")
    #expect(phone.favourites.contains { $0.message.id == m.id && $0.chatId == 103 })
    mac.stop(); phone.stop()
  }

  @Test func aChangeQueuedOfflineNeverUndoesANewerOneFromTheOtherDevice() async {
    let (backend, mac, phone) = await pair()
    await backend.setUnreachable(true)
    await mac.setPinned(101, false)          // made first, waits
    await backend.setUnreachable(false)
    try? await Task.sleep(nanoseconds: 5_000_000)
    await phone.setPinned(102, true)         // a later change of another chat
    await phone.setPinned(101, false)
    await phone.setPinned(101, true)         // ...and of the same chat, newer than the Mac's unpin
    // The Mac has heard all of it, its own unpin still shown over it while it waits.
    await until { pinnedIds(mac) == [102] && mac.chat(102)?.pinOrder == 2 }
    #expect(pinnedIds(mac) == [102])
    await mac.sendPendingChanges()
    await until { pinnedIds(mac) == [101, 102] && pinnedIds(phone) == [101, 102] }
    #expect(pinnedIds(mac) == [101, 102], "the newer pin from the phone holds over the Mac's older unpin")
    #expect(pinnedIds(phone) == [101, 102])
    mac.stop(); phone.stop()
  }

  @Test func aWaitingChangeIsReplacedByANewerOneOfTheSameItemOnly() {
    let q = PendingChanges(url: nil)
    let first = PendingChange(kind: .pin, chatId: 1, on: true, at: 10)
    let newer = PendingChange(kind: .pin, chatId: 1, on: false, at: 20)
    q.put(first); q.put(newer)
    q.put(PendingChange(kind: .pin, chatId: 1, on: true, at: 15))
    #expect(q.pin(1) == newer, "an older change does not replace a newer one")
    q.done(first)
    #expect(q.pin(1) == newer, "the server taking the older change leaves the newer one waiting")
    q.done(newer)
    #expect(q.all.isEmpty)
  }

  /// A pin and a star made in the same millisecond wait in the order they were made, on disk too (it was the
  /// dictionary's order: offlineChangesWaitOnDiskAndGoOutWhenTheServerIsBack was red now and then).
  @Test func changesInOneMillisecondKeepTheirOrder() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("pins-order-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let q = PendingChanges(url: url)
    var made: [String] = []
    for i in Int64(1)...40 {
      let pin = PendingChange(kind: .pin, chatId: i, on: true, at: 1000)
      let star = PendingChange(kind: .star, chatId: i, messageId: i, on: true, at: 1000)
      for c in i % 2 == 0 ? [pin, star] : [star, pin] { q.put(c); made.append(c.key) }
    }
    #expect(q.all.map(\.key) == made)
    #expect(PendingChanges(url: url).all.map(\.key) == made, "and after a restart")
  }

  @Test func aStarTheServerRefusesIsPutBack() async {
    let s = device(DemoBackend(wordDelay: 0))
    await s.refresh(); await s.loadFavourites()
    let before = s.favourites
    let ghost = Message(id: 9_999, chatId: 101, role: "assistant", text: "gone", date: 1)
    await s.setFavourite(ghost, true)
    #expect(s.favourites == before)
    #expect(s.lastError != nil)
    #expect(s.changes.all.isEmpty, "a refusal does not wait for later")
  }

  @Test func theEventsDecode() throws {
    #expect(LiveEvent.decode(Data(#"{"type":"pins","chatIds":[5,3]}"#.utf8)) == .pins([5, 3]))
    let fav = #"{"type":"favourite","chatId":4,"messageId":9,"favourite":true,"favouritedAt":10,"entry":{"chatId":4,"chatTitle":"T","favouritedAt":10,"message":{"id":9,"chatId":4,"role":"assistant","text":"x","date":1,"favourite":true}}}"#
    guard case .favourite(let f)? = LiveEvent.decode(Data(fav.utf8)) else { Issue.record("not decoded"); return }
    #expect(f.chatId == 4 && f.messageId == 9 && f.favourite && f.entry?.chatTitle == "T" && f.entry?.message.id == 9)
    let off = #"{"type":"favourite","chatId":4,"messageId":9,"favourite":false,"favouritedAt":0}"#
    #expect(LiveEvent.decode(Data(off.utf8)) == .favourite(FavouriteChange(chatId: 4, messageId: 9, favourite: false)))
    let chat = try JSONDecoder().decode(Chat.self, from: Data(#"{"id":1,"pinned":true,"pinOrder":3}"#.utf8))
    #expect(chat.pinOrder == 3)
  }
}
