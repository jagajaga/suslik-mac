// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
import UserNotifications

@testable import Suslik
@testable import SuslikKit

/// A text typed under "An urgent ask is waiting" reads as the answer to the person who asked; it would go to his own chat
/// with the bot. Neither the notice nor the Inbox offers a field for it; every other notice does.
/// feature: inbox.reply, asks.list
@MainActor @Suite struct AskNoticeTests {
  private func item(_ kind: String, actions: [InboxItem.Action] = []) -> InboxItem {
    InboxItem(id: "in_1", title: "An urgent ask is waiting", kind: kind, target: kind == "asks" ? "suslik://asks" : nil, actions: actions, createdAt: 0)
  }
  private func buttons(_ i: InboxItem) throws -> [String] {
    let n = Notifier(), id = n.inboxCategory(i)
    return try #require(n.inboxCategories[id]).actions.map(\.identifier)
  }

  @Test func aNoticeOfAQuestionTakesNoReply() throws {
    #expect(try buttons(item("asks")) == ["read"])
    #expect(try buttons(item("info")) == ["reply", "read"])
    #expect(try buttons(item("info", actions: [.init(id: "a", label: "Open")])) == ["action:a", "reply", "read"])
  }

  /// One notifier shows both kinds: the second doesn't take the first one's buttons.
  @Test func theTwoKindsKeepTheirOwnButtons() throws {
    let n = Notifier(), other = n.inboxCategory(item("info")), ask = n.inboxCategory(item("asks"))
    #expect(ask != other)
    #expect(n.inboxCategories[ask]?.actions.contains { $0 is UNTextInputNotificationAction } == false)
    #expect(n.inboxCategories[other]?.actions.contains { $0 is UNTextInputNotificationAction } == true)
  }

  @Test func theInboxPageFollowsIt() throws {
    #expect(!item("asks").takesReply && item("info").takesReply)
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let page = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/InboxViews.swift"), encoding: .utf8)
    let at = try #require(page.range(of: "if item.takesReply {")), field = try #require(page.range(of: "Write to Суслик about this…"))
    #expect(at.upperBound < field.lowerBound)
  }
}
