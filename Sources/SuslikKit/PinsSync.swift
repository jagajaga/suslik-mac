import Foundation

// Pins (in their order) and favourites are the server's, the same on every device at once (owner: "pins
// and favourites must be synced between devices"). A change shows here at once and goes to the gateway with the time
// it was made; the gateway keeps the newest change of each chat and message and tells every device (`pins`,
// `favourite`). Made while the server cannot be reached, the change waits on disk (as the outbox's messages do) and
// goes out when the connection is back; it never undoes a later change from another device (the server compares times).

/// A star given or taken on some device (the `favourite` event).
public struct FavouriteChange: Sendable, Equatable {
  public var chatId: Int64
  public var messageId: Int64
  public var favourite: Bool
  /// The Favourites list's item when starred.
  public var entry: Favourite?
  public init(chatId: Int64, messageId: Int64, favourite: Bool, entry: Favourite? = nil) {
    self.chatId = chatId; self.messageId = messageId; self.favourite = favourite; self.entry = entry
  }
}

/// A pin, star or new order of the pinned chats made here that the server has not taken yet.
public struct PendingChange: Codable, Hashable, Sendable {
  public enum Kind: String, Codable, Sendable { case pin, star, order }
  public var kind: Kind
  public var chatId: Int64
  /// The starred message (stars only).
  public var messageId: Int64 = 0
  public var on: Bool
  /// When it was made here (ms since 1970): the server keeps the newest change of an item.
  public var at: Int64
  /// The Favourites item it adds (a star given), so the list shows it while it waits.
  public var entry: Favourite?
  /// The pinned chats in their new order, top first (an order only; feature: chats.pins.reorder).
  public var order: [Int64]?

  /// One per chat's pin, per message's star, and one order (the newest).
  public var key: String {
    switch kind {
    case .pin: "pin:\(chatId)"
    case .star: "star:\(chatId):\(messageId)"
    case .order: "order"
    }
  }
}

/// The changes waiting for the server, one per chat or message (the newest), kept on disk when given a file.
public final class PendingChanges: @unchecked Sendable {
  private let url: URL?
  private let lock = NSLock()
  private var items: [String: PendingChange] = [:]
  /// The order they were made in: two changes in one millisecond (a pin and a star, one after the other) have the
  /// same [at], and a dictionary's order then decided which went first (PinsSyncTests, red now and then).
  private var made: [String: Int] = [:]
  private var count = 0

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([PendingChange].self, from: d) {
      for c in saved { items[c.key] = c; made[c.key] = count; count += 1 }
    }
  }

  /// Oldest first, as they were made.
  public var all: [PendingChange] {
    lock.withLock { items.values.sorted { ($0.at, made[$0.key] ?? 0) < ($1.at, made[$1.key] ?? 0) } }
  }
  public func pin(_ chatId: Int64) -> PendingChange? { lock.withLock { items["pin:\(chatId)"] } }
  public func star(_ chatId: Int64, _ messageId: Int64) -> PendingChange? { lock.withLock { items["star:\(chatId):\(messageId)"] } }
  /// The order of the pinned chats made here and not sent yet (feature: chats.pins.reorder).
  public var order: [Int64]? { lock.withLock { items["order"]?.order } }

  public func put(_ c: PendingChange) {
    lock.withLock { if (items[c.key]?.at ?? .min) <= c.at { items[c.key] = c; made[c.key] = count; count += 1 } }
    save()
  }

  /// Drops [c] once the server has it, unless a newer change of the same item was made meanwhile.
  public func done(_ c: PendingChange) {
    lock.withLock { if items[c.key]?.at == c.at { items[c.key] = nil } }
    save()
  }

  private func save() {
    guard let url else { return }
    let snapshot = all
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    if let data = try? JSONEncoder().encode(snapshot) { try? data.write(to: url, options: .atomic) }
  }
}

public extension Backend {
  /// PUT /api/v1/pins/:chatId: pins (to the top) or unpins as of [at] (ms); the pinned chats in order, top first. A
  /// backend without pins pins through the chat's PATCH (nil: the order comes with its events).
  func setPin(chatId: Int64, pinned: Bool, at: Int64) async throws -> [Int64]? {
    _ = try await updateChat(chatId: chatId, patch: ChatPatch(pinned: pinned))
    return nil
  }

  /// POST/DELETE …/favourite as of [at] (ms): the message as the server has it now.
  func setFavourite(chatId: Int64, messageId: Int64, on: Bool, at: Int64) async throws -> Message {
    try await setFavourite(chatId: chatId, messageId: messageId, on: on)
  }
}

extension Chat {
  /// Sort key among the pinned chats: a pin on its way first (newest on top), then the server's order, then those
  /// without one (a server before the order: by last activity, as before).
  var pinRank: (Int, Int) {
    pinOrder < 0 ? (0, pinOrder) : pinOrder > 0 ? (1, pinOrder) : (2, 0)
  }
}

extension Store {
  static var nowMs: Int64 { Int64((Date().timeIntervalSince1970 * 1000).rounded()) }

  // MARK: pins

  /// Pins (on top) or unpins a chat: at once here, on every device once the server has it; kept and sent later when
  /// the server cannot be reached; put back if the server refuses.
  public func setPinned(_ chatId: Int64, _ on: Bool) async {
    guard let before = chat(chatId) else { return }
    let change = PendingChange(kind: .pin, chatId: chatId, on: on, at: Store.nowMs)
    showPin(change)
    // Waiting from the start, not only once the server is found away: a chat list that arrives while it is asked (a
    // refresh under way) keeps the pin shown (withPendingPin) instead of putting the server's old order back.
    changes.put(change)
    do {
      let order = try await backend.setPin(chatId: chatId, pinned: on, at: change.at)
      changes.done(change)
      if let order { applyPins(order) }
    } catch let e as GatewayError where e.isNetwork {
      // kept: sent on the next connect
    } catch {
      changes.done(change)
      if let now = chat(chatId), now.pinned == on { var c = now; c.pinned = before.pinned; c.pinOrder = before.pinOrder; place(others(chatId) + [c]) }
      lastError = PlainReason.of(error)
    }
  }

  /// Several chats at once (the selection's Pin): each as above, the last one on top.
  public func setPinned(_ ids: [Int64], _ on: Bool) async {
    for id in ids { await setPinned(id, on) }
  }

  /// A pin or unpin as it shows before the server answers.
  private func showPin(_ change: PendingChange) {
    guard var c = chat(change.chatId) else { return }
    if change.on { if !c.pinned || c.pinOrder == 0 { c.pinOrder = -Int(change.at) } } else { c.pinOrder = 0 }
    c.pinned = change.on
    place(others(change.chatId) + [c])
  }

  private func others(_ chatId: Int64) -> [Chat] { (chats + archived).filter { $0.id != chatId } }

  /// The server's order of the pinned chats (the `pins` event, a pin's answer); a change still waiting here wins.
  func applyPins(_ server: [Int64]) {
    // An order made here and not sent yet goes over the server's, as the server will put it (PinOrder.merge).
    let order = changes.order.map { PinOrder.merge($0, into: server) } ?? server
    let rank = Dictionary(order.enumerated().map { ($1, $0 + 1) }, uniquingKeysWith: { a, _ in a })
    place((chats + archived).map { chat in
      var c = chat
      if let p = changes.pin(c.id) { c.pinned = p.on; c.pinOrder = p.on ? (rank[c.id] ?? -Int(p.at)) : 0; return c }
      c.pinned = rank[c.id] != nil
      c.pinOrder = rank[c.id] ?? 0
      return c
    })
  }

  /// A chat from the server with the pin still waiting here applied over it.
  func withPendingPin(_ chat: Chat) -> Chat {
    guard let p = changes.pin(chat.id) else { return chat }
    var c = chat
    if p.on != c.pinned { c.pinned = p.on; c.pinOrder = p.on ? -Int(p.at) : 0 }
    return c
  }

  // MARK: favourites

  /// Stars a message (or takes the star off): at once here, in the Favourites list too; on every device once the
  /// server has it; kept and sent later when the server cannot be reached; put back if the server refuses.
  public func setFavourite(_ m: Message, _ on: Bool) async {
    guard m.id > 0 else { return }
    var starred = m
    starred.favourite = true
    let at = Store.nowMs
    let entry = on ? Favourite(chatId: m.chatId, chatTitle: chat(m.chatId)?.displayTitle ?? "", favouritedAt: TimeInterval(at / 1000), message: starred) : nil
    let held = favourites.first { $0.chatId == m.chatId && $0.message.id == m.id }
    let change = PendingChange(kind: .star, chatId: m.chatId, messageId: m.id, on: on, at: at, entry: entry)
    showStar(m.chatId, m.id, on, entry: entry)
    do {
      let now = try await backend.setFavourite(chatId: m.chatId, messageId: m.id, on: on, at: at)
      // A newer change from another device may have won: the server's state is the one shown.
      if now.favourite != on { showStar(m.chatId, m.id, now.favourite, entry: held) }
    } catch let e as GatewayError where e.isNetwork {
      changes.put(change)
    } catch {
      showStar(m.chatId, m.id, !on, entry: held ?? (on ? nil : entry))
      lastError = PlainReason.of(error)
    }
  }

  /// The star on the message held here and in the Favourites list (newest star first).
  func showStar(_ chatId: Int64, _ messageId: Int64, _ on: Bool, entry: Favourite?) {
    if let i = messages[chatId]?.firstIndex(where: { $0.id == messageId }), messages[chatId]?[i].favourite != on {
      messages[chatId]?[i].favourite = on
    }
    var list = favourites.filter { !($0.chatId == chatId && $0.message.id == messageId) }
    if on {
      var item = entry ?? messages[chatId]?.first(where: { $0.id == messageId }).map {
        Favourite(chatId: chatId, chatTitle: chat(chatId)?.displayTitle ?? "", favouritedAt: Date().timeIntervalSince1970, message: $0)
      }
      item?.message.favourite = true
      if let item { list.append(item) }
    }
    list.sort { ($0.favouritedAt, $0.chatId, $0.message.id) > ($1.favouritedAt, $1.chatId, $1.message.id) }
    if list != favourites { favourites = list }
  }

  /// A star from another device (the `favourite` event); a change still waiting here wins until it is sent.
  func applyFavourite(_ f: FavouriteChange) {
    guard changes.star(f.chatId, f.messageId) == nil else { return }
    showStar(f.chatId, f.messageId, f.favourite, entry: f.entry)
  }

  /// The server's Favourites list with the stars still waiting here applied over it.
  func withPendingStars(_ list: [Favourite]) -> [Favourite] {
    let waiting = changes.all.filter { $0.kind == .star }
    guard !waiting.isEmpty else { return list }
    var out = list.filter { f in !waiting.contains { $0.chatId == f.chatId && $0.messageId == f.message.id } }
    out += waiting.compactMap { $0.on ? $0.entry : nil }
    return out.sorted { ($0.favouritedAt, $0.chatId, $0.message.id) > ($1.favouritedAt, $1.chatId, $1.message.id) }
  }

  // MARK: waiting changes

  /// Sends the changes made while the server could not be reached, oldest first (on every reconnect). One the server
  /// refuses (its chat or message is gone) is dropped; a network failure keeps the rest for the next time.
  func sendPendingChanges() async {
    for c in changes.all {
      do {
        // The server's answer is shown: when a newer change from another device won, no event says so.
        switch c.kind {
        case .pin:
          let order = try await backend.setPin(chatId: c.chatId, pinned: c.on, at: c.at)
          changes.done(c)
          if let order { applyPins(order) }
        case .order:
          let order = try await backend.reorderPins(chatIds: c.order ?? [], at: c.at)
          changes.done(c)
          applyPins(order ?? pinnedOrder)
        case .star:
          let m = try await backend.setFavourite(chatId: c.chatId, messageId: c.messageId, on: c.on, at: c.at)
          changes.done(c)
          if changes.star(c.chatId, c.messageId) == nil {
            var entry = c.entry
            if m.favourite, entry == nil { entry = favourites.first { $0.chatId == c.chatId && $0.message.id == c.messageId } }
            showStar(c.chatId, c.messageId, m.favourite, entry: entry)
          }
        }
      } catch let e as GatewayError where e.isNetwork {
        return
      } catch {
        changes.done(c)
      }
    }
  }
}
