import Foundation
import Testing
@testable import SuslikKit

// feature: setup.local_mac

extension StubbedNetworkTests {
  @Suite struct KeyCheckTests {
    @Test func anAcceptedKeyIsOk() async throws {
      StubURLProtocol.reset()
      StubURLProtocol.reply { _ in (200, Data("{}".utf8)) }
      #expect(await KeyCheck.check(.anthropicKey, key: "sk-ant-x", protocols: [StubURLProtocol.self]) == .ok)
      let r = try #require(StubURLProtocol.requests.last)
      #expect(r.url?.absoluteString == "https://api.anthropic.com/v1/models")
      #expect(r.httpMethod == "GET")
      #expect(r.value(forHTTPHeaderField: "x-api-key") == "sk-ant-x")
      #expect(r.value(forHTTPHeaderField: "anthropic-version") == "2023-06-01")
      #expect(!r.url!.absoluteString.contains("sk-ant-x"))
    }

    @Test func openAIUsesABearerToken() async throws {
      StubURLProtocol.reset()
      StubURLProtocol.reply { _ in (200, Data("{}".utf8)) }
      #expect(await KeyCheck.check(.openaiKey, key: " sk-oa-y \n", protocols: [StubURLProtocol.self]) == .ok)
      let r = try #require(StubURLProtocol.requests.last)
      #expect(r.url?.absoluteString == "https://api.openai.com/v1/models")
      #expect(r.value(forHTTPHeaderField: "Authorization") == "Bearer sk-oa-y")
    }

    @Test func aRefusedKeyIsRejected() async {
      StubURLProtocol.reset()
      StubURLProtocol.reply { _ in (401, Data()) }
      #expect(await KeyCheck.check(.anthropicKey, key: "bad", protocols: [StubURLProtocol.self]) == .rejected)
      StubURLProtocol.reply { _ in (403, Data()) }
      #expect(await KeyCheck.check(.openaiKey, key: "bad", protocols: [StubURLProtocol.self]) == .rejected)
    }

    @Test func noAnswerIsUnreachable() async {
      StubURLProtocol.reset()
      StubURLProtocol.fail(.notConnectedToInternet)
      #expect(await KeyCheck.check(.anthropicKey, key: "k", protocols: [StubURLProtocol.self]) == .unreachable)
      StubURLProtocol.reply { _ in (503, Data()) }
      #expect(await KeyCheck.check(.anthropicKey, key: "k", protocols: [StubURLProtocol.self]) == .unreachable)
    }
  }
}
