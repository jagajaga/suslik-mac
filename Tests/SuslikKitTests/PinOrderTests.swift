import Foundation
import Testing
@testable import SuslikKit

/// Pinned chats in the order he puts them (PinOrder.swift): the order's rules, and the order the same on every device
/// (two stores on one demo server stand for the Mac and the phone).
@MainActor @Suite struct PinOrderTests {
  func device(_ backend: DemoBackend) -> Store {
    let s = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: backend, outbox: Outbox(url: nil))
    s.changes = PendingChanges(url: nil)
    return s
  }

  func pair() async -> (DemoBackend, Store, Store) {
    let backend = DemoBackend(wordDelay: 0)
    let mac = device(backend), phone = device(backend)
    for s in [mac, phone] { s.start(); await s.refresh() }
    await until("both live") { mac.live && phone.live }
    return (backend, mac, phone)
  }

  func pinnedIds(_ s: Store) -> [Int64] { s.chats.filter(\.pinned).map(\.id) }

  // feature: chats.pins.reorder
  @Test func theGatewaysRuleForANewOrder() {
    #expect(PinOrder.merge([3, 1], into: [1, 2, 3]) == [3, 1, 2], "the named ones on top, the others after in theirs")
    #expect(PinOrder.merge([9, 2], into: [1, 2]) == [2, 1], "never pins a chat that is not pinned")
    #expect(PinOrder.merge([], into: [1, 2]) == [1, 2])
    #expect(PinOrder.merge([2, 2, 1], into: [1, 2]) == [2, 1], "an id twice counts once")
  }

  // feature: chats.pins.reorder
  @Test func movesAsTheListsDragMovesThem() {
    // SwiftUI's onMove: [from] before the row at [to].
    #expect(PinOrder.move([1, 2, 3, 4], from: IndexSet(integer: 0), to: 3) == [2, 3, 1, 4])
    #expect(PinOrder.move([1, 2, 3, 4], from: IndexSet(integer: 3), to: 0) == [4, 1, 2, 3])
    #expect(PinOrder.move([1, 2, 3, 4], from: IndexSet(integer: 1), to: 4) == [1, 3, 4, 2])
    // A folder's list shows pinned 1 and 3 of the pinned 1, 2, 3, then unpinned 7: 3 moved above 1 swaps their places;
    // 2, not on screen, keeps its own.
    #expect(PinOrder.moved([1, 3, 7], pinned: [1, 2, 3], from: IndexSet(integer: 1), to: 0) == [3, 2, 1])
    // A pinned row dropped under the unpinned ones ends last of the pinned on screen.
    #expect(PinOrder.moved([1, 3, 7], pinned: [1, 2, 3], from: IndexSet(integer: 0), to: 3) == [3, 2, 1])
    // An unpinned row moved changes nothing.
    #expect(PinOrder.moved([1, 3, 7], pinned: [1, 2, 3], from: IndexSet(integer: 2), to: 0) == nil)
    #expect(PinOrder.moved([1, 3, 7], pinned: [1, 2, 3], from: IndexSet(integer: 0), to: 0) == nil)
  }

  // feature: chats.pins.reorder
  @Test func aDropTakesTheTargetsPlace() {
    #expect(PinOrder.dropped(1, on: 3, pinned: [1, 2, 3]) == [2, 3, 1], "dragged down: after the target")
    #expect(PinOrder.dropped(3, on: 1, pinned: [1, 2, 3]) == [3, 1, 2], "dragged up: before it")
    #expect(PinOrder.dropped(2, on: 2, pinned: [1, 2, 3]) == nil)
    #expect(PinOrder.dropped(9, on: 2, pinned: [1, 2, 3]) == nil, "a chat that is not pinned is not moved among them")
  }

  // feature: chats.pins.reorder
  @Test func aNewOrderOnTheMacReachesThePhone() async {
    let (_, mac, phone) = await pair()
    await mac.setPinned(104, true)
    await mac.setPinned(103, true)
    await until("three pinned on the phone") { pinnedIds(phone) == [103, 104, 101] }
    let order = PinOrder.dropped(103, on: 101, pinned: mac.pinnedOrder)
    #expect(order == [104, 101, 103])
    await mac.reorderPins(order ?? [])
    #expect(pinnedIds(mac) == [104, 101, 103], "at once here")
    await until("the order on the phone") { pinnedIds(phone) == [104, 101, 103] }
    #expect(pinnedIds(phone) == [104, 101, 103], "and on the other device, without a refresh")
    #expect(mac.lastError == nil)
    mac.stop(); phone.stop()
  }

  // feature: chats.pins.reorder
  @Test func anOrderMadeOfflineWaitsAndGoesOutWhenTheServerIsBack() async {
    let (backend, mac, phone) = await pair()
    await mac.setPinned(104, true)
    await until { pinnedIds(phone) == [104, 101] }
    await backend.setUnreachable(true)
    await mac.reorderPins([101, 104])
    #expect(pinnedIds(mac) == [101, 104], "shown at once")
    #expect(mac.lastError == nil, "no error for a change that only waits")
    #expect(mac.changes.order == [101, 104])
    // The server's old order meanwhile does not take it away.
    mac.apply(.pins([104, 101]))
    #expect(pinnedIds(mac) == [101, 104])
    await backend.setUnreachable(false)
    await mac.sendPendingChanges()
    #expect(mac.changes.all.isEmpty)
    await until("the phone has it") { pinnedIds(phone) == [101, 104] }
    #expect(pinnedIds(phone) == [101, 104])
    mac.stop(); phone.stop()
  }
}
