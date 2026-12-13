import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The app icon's number on the iPhone (feature: app.badge): the unread chats, as the Chats tab and the Mac's Dock
/// count them; never the demo's.
// feature: app.badge
@MainActor @Suite(.serialized) struct BadgePhoneTests {
  @Test func theIconCountsTheUnreadChats() async throws {
    let m = PhoneModel()
    m.persists = false
    m.open(Session(server: "https://badge.example", token: "badge-token", ownerName: "Owner", botName: "Bot"), backend: DemoBackend(wordDelay: 0), persist: false)
    let store = try #require(m.store)
    for _ in 0..<50 where store.chats.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    let read = try #require(store.chats.first { $0.unreadCount == 0 && !$0.markedUnread })
    let before = PhonePush.badgeCount(store)
    #expect(before == store.chats.filter { $0.unreadCount > 0 || $0.markedUnread }.count)
    await store.setUnread(read.id, true)
    #expect(PhonePush.badgeCount(store) == before + 1, "Mark as Unread counts")
    // (Other suites hand the shared PhonePush their own models: this one's again, with no wait before the check.)
    PhonePush.shared.model = m
    PhonePush.shared.showBadge(PhonePush.badgeCount(store))
    #expect(PhonePush.shared.badge == before + 1)
    PhonePush.shared.signedOut()
    #expect(PhonePush.shared.badge == 0, "signed out: no number on the icon")

    // The demo's made-up chats never reach the icon.
    m.openDemo()
    PhonePush.shared.model = m
    PhonePush.shared.showBadge(7)
    #expect(PhonePush.shared.badge == 0)
  }
}
