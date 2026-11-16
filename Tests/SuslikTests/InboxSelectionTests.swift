import Foundation
import Testing
import SuslikKit
@testable import Suslik

/// Several notifications read or dismissed together, and Mark All as Read (feature: inbox.multiselect).
@MainActor @Suite struct InboxSelectionTests {
  func sections() -> Sections {
    Sections(store: Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0),
                          outbox: Outbox(url: nil)))
  }

  @Test func aSelectionIsReadTogetherAndTheServerAgrees() async {
    let s = sections()
    await s.loadInbox()
    let unread = s.inbox.filter { !$0.read }.map(\.id)
    #expect(unread.count >= 2)
    let two = Set(unread.prefix(2))
    await s.markRead(two)
    #expect(s.inbox.filter { two.contains($0.id) }.allSatisfy { $0.read })
    #expect(s.inboxUnread == unread.count - 2)
    await s.loadInbox()
    #expect(s.inbox.filter { two.contains($0.id) }.allSatisfy { $0.read })
  }

  @Test func markAllAsReadLeavesNothingUnread() async {
    let s = sections()
    await s.loadInbox()
    #expect(s.inboxUnread > 0)
    await s.markAllRead()
    #expect(s.inboxUnread == 0)
    await s.loadInbox()
    #expect(s.inboxUnread == 0)
  }

  @Test func dismissingASelectionMovesOnToTheNextOne() async {
    let s = sections()
    await s.loadInbox()
    let ids = s.inbox.map(\.id)
    #expect(ids.count >= 3)
    s.inboxSelection = ids[1]
    s.inboxChosen = [ids[0], ids[1]]
    s.dismiss(s.inboxChosen)
    #expect(s.inbox.map(\.id) == Array(ids.dropFirst(2)))
    #expect(s.inboxSelection == ids[2] && s.inboxChosen == [ids[2]])
  }
}
