// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
import Testing
@testable import SuslikKit

// feature: connect.extensions
@Suite struct AIAccountTests {
  @MainActor @Test func visitExchangesTicketAndSavesRules() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoAIAccount()
    let model = AIAccountModel(backend: demo)
    await model.open()
    #expect(model.error == nil)
    #expect(model.status?.selected == .claude)
    #expect(model.status?.ready.count == 4)
    var rule = try #require(model.status?.circle)
    rule.order = [.codex, .claude]
    rule.enabled = true
    rule.outages = true
    await model.save(rule)
    #expect(model.status?.circle == rule)
    #expect(model.status?.selected == .claude)
    await model.use(.codex)
    #expect(model.status?.selected == .codex)
    #expect(model.status?.circle == rule)
    #expect(!model.working)
  }

  @MainActor @Test func reopenDuringSwitchKeepsConfirmedSelectionAndTargetSeparate() async throws {
    let demo = DemoBackend(wordDelay: 0)
    await demo.demoAIAccount(switching: true)
    let model = AIAccountModel(backend: demo)
    let poll = Task { await model.open() }
    defer { poll.cancel() }
    for _ in 0..<100 where model.switchingTo == nil { try await Task.sleep(for: .milliseconds(50)) }
    #expect(model.switchingTo == .codex)
    #expect(model.status?.selected == .claude)
    #expect(model.status?.ready.count == 4)
    #expect(model.working)
    await model.use(.codexKey)
    #expect(model.switchingTo == .codex)
  }

  @Test func circleRequiresReadyAccountsAndConsent() throws {
    var rule = AIAccount.Circle()
    rule.enabled = true
    rule.add(.claude)
    rule.add(.claude)
    #expect(rule.order == [.claude])
    #expect(rule.issue(selected: .claude, ready: AIAccount.allCases) != nil)
    rule.add(.codex)
    #expect(rule.issue(selected: nil, ready: AIAccount.allCases) != nil)
    #expect(rule.issue(selected: .claudeKey, ready: AIAccount.allCases) != nil)
    #expect(rule.issue(selected: .claude, ready: [.claude]) != nil)
    #expect(rule.issue(selected: .claude, ready: AIAccount.allCases) == nil)
    rule.limits = false
    #expect(rule.issue(selected: .claude, ready: AIAccount.allCases) != nil)
    rule.outages = true
    rule.add(.claudeKey)
    #expect(rule.issue(selected: .claude, ready: AIAccount.allCases) != nil)
    rule.paid = true
    #expect(rule.issue(selected: .claude, ready: AIAccount.allCases) == nil)
    rule.add(.codexKey)
    #expect(!rule.paid)
    let request = AIAccountModel.Request(action: .circle, ticket: String(repeating: "a", count: 43), circle: rule)
    #expect(try JSONEncoder().encode(request).count <= 256)
  }

  @Test func noOwnerTicketsInEitherCacheShape() throws {
    let url = "https://example.test/api/v1/connect/ai#" + String(repeating: "c", count: 43)
    let entry: [String: Any] = ["id": AIAccount.controlID, "link": ["url": url]]
    let normal: [String: Any] = ["id": "other", "link": ["url": "https://example.test/help"]]
    let data = try JSONSerialization.data(withJSONObject: ["extensions": [entry, normal], "more": ["connectors": [entry]]])
    let clean = String(decoding: Connections.withoutSignIns(data), as: UTF8.self)
    #expect(!clean.contains(String(repeating: "c", count: 43)))
    #expect(clean.contains("help"))
  }
}
