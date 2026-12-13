import Foundation

// Pinned chats in the order he puts them (feature: chats.pins.reorder): dragged on the Mac, moved in the iPhone's Select
// mode; the order is the server's (PUT /api/v1/pins), the same on every device. The order's rules live here once: both
// apps move rows with them, and the demo server keeps the order with them as the gateway does.

public enum PinOrder {
  /// The gateway's rule for PUT /api/v1/pins: the pinned chats among [requested] take the top places in that order, the
  /// other pinned chats follow in theirs. Never pins or unpins: an id of [requested] that is not in [pinned] is dropped.
  public static func merge(_ requested: [Int64], into pinned: [Int64]) -> [Int64] {
    let isPinned = Set(pinned)
    var seen = Set<Int64>()
    let top = requested.filter { isPinned.contains($0) && seen.insert($0).inserted }
    return top + pinned.filter { !seen.contains($0) }
  }

  /// SwiftUI's move ([from]: the rows moved, [to]: the row they go before, as `onMove` says it) on [list].
  public static func move(_ list: [Int64], from: IndexSet, to: Int) -> [Int64] {
    let moving = from.sorted().filter { list.indices.contains($0) }.map { list[$0] }
    var rest = list.enumerated().filter { !from.contains($0.offset) }.map(\.element)
    let above = from.filter { $0 < to }.count
    rest.insert(contentsOf: moving, at: min(max(to - above, 0), rest.count))
    return rest
  }

  /// The whole pinned order after rows of a list were moved: [list] is the list on screen (a folder's shows only some of
  /// the pinned chats, with unpinned ones under them), [pinned] every pinned chat, top first. The pinned chats on screen
  /// take their new order in the places they held; the others keep theirs. A pinned row dropped among the unpinned ones
  /// ends last of the pinned on screen; an unpinned row moved changes nothing. nil when the order stays as it was.
  public static func moved(_ list: [Int64], pinned: [Int64], from: IndexSet, to: Int) -> [Int64]? {
    let isPinned = Set(pinned)
    let after = move(list, from: from, to: to).filter { isPinned.contains($0) }
    let onScreen = Set(after)
    var next = after.makeIterator()
    let order = pinned.map { onScreen.contains($0) ? (next.next() ?? $0) : $0 }
    return order == pinned ? nil : order
  }

  /// [id] dropped on the pinned row [target] (the Mac's drag): it takes that row's place, the rows between move up or
  /// down by one. nil when either is not pinned, or nothing moves.
  public static func dropped(_ id: Int64, on target: Int64, pinned: [Int64]) -> [Int64]? {
    guard id != target, let from = pinned.firstIndex(of: id), let at = pinned.firstIndex(of: target) else { return nil }
    return moved(pinned, pinned: pinned, from: IndexSet(integer: from), to: from < at ? at + 1 : at)
  }
}

public extension Backend {
  /// PUT /api/v1/pins (backends without it: not here): the pinned chats among [chatIds] on top in that order, as of
  /// [at] (ms); the pinned chats in order, or nil when the backend has no order.
  func reorderPins(chatIds: [Int64], at: Int64) async throws -> [Int64]? {
    throw GatewayError(status: 501, message: "Reordering pinned chats is not supported here")
  }
}

extension GatewayClient {
  public func reorderPins(chatIds: [Int64], at: Int64) async throws -> [Int64]? {
    let data = try await call(try request("api/v1/pins", method: "PUT", json: ["chatIds": chatIds, "at": at] as [String: Any]))
    return try decode([Int64].self, data, key: "chatIds")
  }
}

extension Store {
  /// Every pinned chat (archived ones too), top first, as shown now.
  public var pinnedOrder: [Int64] {
    (chats + archived).filter(\.pinned).sorted { ($0.pinRank.0, $0.pinRank.1, -$0.updatedAt) < ($1.pinRank.0, $1.pinRank.1, -$1.updatedAt) }.map(\.id)
  }

  /// The pinned chats in this order (PinOrder.moved / dropped): at once here, on every device once the server has it;
  /// kept and sent later when the server cannot be reached; put back if the server refuses.
  public func reorderPins(_ order: [Int64]) async {
    let before = pinnedOrder
    guard !order.isEmpty, PinOrder.merge(order, into: before) != before else { return }
    let change = PendingChange(kind: .order, chatId: 0, on: true, at: Store.nowMs, order: order)
    // Waiting from the start (as a pin): a chat list or a `pins` event that arrives meanwhile keeps the new order.
    changes.put(change)
    applyPins(before)
    do {
      let server = try await backend.reorderPins(chatIds: order, at: change.at)
      changes.done(change)
      applyPins(server ?? pinnedOrder)
    } catch let e as GatewayError where e.isNetwork {
      // kept: sent on the next connect
    } catch {
      changes.done(change)
      applyPins(before)
      lastError = PlainReason.of(error)
    }
  }
}
