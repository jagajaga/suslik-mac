import Foundation
import Testing
import SuslikKit
@testable import Suslik

/// A learned skill's page on the iPhone (the Mac's SkillView, shared): its link opens it, and the page it reads has
/// what changed and the whole skill.
@MainActor @Suite struct SkillPhoneTests {
  // feature: skills
  @Test func aSkillLinkOpensItsPage() async throws {
    let m = PhoneModel()
    m.openDemo()
    m.handle(URL(string: "suslik://skill/gmail-bulk-triage?at=5")!)
    let r = try #require(m.skillRequest)
    #expect(r == SkillRoute(name: "gmail-bulk-triage", at: 5))
    let store = try #require(m.store)
    let page = try await store.backend.skill(r.name, at: r.at)
    #expect(page.heading == "Gmail bulk triage" && page.change?.diff?.isEmpty == false && !page.body.isEmpty)
  }
}
