import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The iPhone's Inbox on the demo: the shared InboxModel's steps as its screens take them.
@MainActor @Suite struct InboxPhoneTests {
  private func demo() -> (PhoneModel, InboxModel) {
    let m = PhoneModel()
    m.openDemo()
    return (m, InboxModel(store: m.store!))
  }

  // feature: inbox.open
  /// Open: an item with a link follows it, one without starts its chat; a suslik://inbox link opens the item's page.
  @Test func openFollowsTheLinkOrStartsTheChat() async throws {
    let (m, inbox) = demo()
    await inbox.load()
    let standup = try #require(inbox.items.first { $0.id == "n_standup" })
    #expect(try await inbox.open(standup) == .target("suslik://meeting/rec_coffee"))
    #expect(inbox.items.first { $0.id == "n_standup" }?.read == true, "opening reads it")
    let mail = try #require(inbox.items.first { $0.id == "n_mail" })
    guard case .chat = try await inbox.open(mail) else { Issue.record("no chat"); return }
    m.handle(URL(string: "suslik://inbox/n_mail")!)
    #expect(m.inboxRequest == InboxRequest(id: "n_mail"))
    m.handle(URL(string: "suslik://inbox")!)
    #expect(m.inboxRequest == InboxRequest(id: nil))
  }

  // feature: inbox.reply
  /// A reply and a button go to the item's chat, his words and the button's as the server shapes them.
  @Test func replyAndButtonsGoToTheChat() async throws {
    let (_, inbox) = demo()
    await inbox.load()
    let mail = try #require(inbox.items.first { $0.id == "n_mail" })
    let chat = try await inbox.reply(mail, text: "Draft them for me")
    #expect(try await inbox.act(mail, mail.actions[0]) == chat)
  }

  // feature: inbox, inbox.multiselect
  /// Several read at once, Mark All as Read, Dismiss.
  @Test func readSeveralAllAndDismiss() async throws {
    let (_, inbox) = demo()
    await inbox.load()
    let unread = inbox.items.filter { !$0.read }.map(\.id)
    #expect(unread.count >= 3)
    await inbox.markRead(Set(unread.prefix(2)))
    #expect(inbox.unread == unread.count - 2)
    await inbox.markAllRead()
    #expect(inbox.unread == 0)
    let n = inbox.items.count
    inbox.dismiss(["n_backup"])
    #expect(inbox.items.count == n - 1)
  }

  // feature: connect.proposals
  /// An add-on the assistant proposed: its Inbox item's Review and Approve opens its approval sheet in Settings ▸
  /// Connections (suslik://connector-proposal/<id>, as Android's link).
  @Test func aProposalOpensItsApprovalSheet() async throws {
    let (m, inbox) = demo()
    await inbox.load()
    let item = try #require(inbox.items.first { $0.id == DemoSections.proposalItem })
    #expect(InboxLook.openTitle(item) == "Review and Approve")
    guard case .target(let t) = try await inbox.open(item) else { Issue.record("no link"); return }
    m.handle(try #require(URL(string: t)))
    #expect(m.settingsRequest?.settingsPage == .connections)
    #expect(m.settingsRequest?.connection == "p00000000000000a1")
    #expect(SuslikLink(string: "suslik://connector-proposal/../x") == nil)
  }
}
