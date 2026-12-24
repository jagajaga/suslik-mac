import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// suslik:// links on the iPhone: each opens the place the iPhone has for it.
@MainActor @Suite struct DeepLinkPhoneTests {
  // feature: deeplinks
  @Test func eachLinkOpensItsPlace() {
    let m = PhoneModel()
    m.openDemo()
    m.handle(URL(string: "suslik://meetings")!)
    #expect(m.tabRequest == .meetings && m.meetingRequest == nil)
    m.handle(URL(string: "suslik://meeting/rec_coffee")!)
    #expect(m.tabRequest == .meetings && m.meetingRequest == "rec_coffee")
    m.handle(URL(string: "suslik://files")!)
    #expect(m.tabRequest == .files)
    m.handle(URL(string: "suslik://chats")!)
    #expect(m.tabRequest == .chats)
    m.handle(URL(string: "suslik://memory")!)
    #expect(m.placeRequest == .memory && m.memoryRequest == nil)
    // feature: memory.cards
    m.handle(URL(string: "suslik://memory/cards")!)
    #expect(m.placeRequest == .memory && m.memoryRequest == .cards)
    m.handle(URL(string: "suslik://people")!)
    #expect(m.placeRequest == .people)
    m.handle(URL(string: "suslik://notes")!)
    #expect(m.placeRequest == .notes)
    m.handle(URL(string: "suslik://inbox/n_mail")!)
    #expect(m.inboxRequest == InboxRequest(id: "n_mail"))
    m.handle(URL(string: "suslik://skill/gmail-bulk-triage")!)
    #expect(m.skillRequest?.name == "gmail-bulk-triage")
  }
}
