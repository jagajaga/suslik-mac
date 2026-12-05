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

    // MARK: redirects (every key and server is invented, and nothing leaves the process)

    static let key = "sk-invented"
    static let providers: [AIProvider] = [.anthropicKey, .openaiKey]

    /// [r] at another address with all it had, the key too.
    static func kept(_ r: URLRequest, at address: String) -> URLRequest {
      var next = r
      next.url = URL(string: address)!
      return next
    }

    /// Whether the key is anywhere in [r].
    static func hasKey(_ r: URLRequest) -> Bool {
      let values = (r.allHTTPHeaderFields ?? [:]).values.joined(separator: "\n")
      let body = r.httpBody.map { String(decoding: $0, as: UTF8.self) } ?? ""
      return [values, body, r.url?.absoluteString ?? ""].contains { $0.contains(key) }
    }

    /// Where a redirect away from a provider's server goes: another name, one that only begins with its own, or its own
    /// name without TLS or at another port.
    enum Away: CaseIterable, Sendable {
      case name, longerName, plain, port

      func address(_ host: String) -> String {
        switch self {
        case .name: "https://other.example.test/next"
        case .longerName: "https://\(host).other.example.test/next"
        case .plain: "http://\(host)/next"
        case .port: "https://\(host):8443/next"
        }
      }
    }

    /// Another server is asked, without the key or anything else of the check. What it answers is no verdict: the key
    /// is used as typed, as when it can't be checked.
    @Test(arguments: providers, Away.allCases) func anotherServerNeverHasTheKey(provider: AIProvider, away: Away) async throws {
      for code in [301, 302, 303, 307, 308] {
        for status in [200, 401, 503] {
          StubURLProtocol.reset()
          StubURLProtocol.respond { r in
            if r.url!.path == "/v1/models" { return .redirect(code, Self.kept(r, at: away.address(r.url!.host()!))) }
            return .answer(status, Data("{}".utf8), [:])
          }
          let verdict = await KeyCheck.check(provider, key: Self.key, protocols: [StubURLProtocol.self])
          #expect(verdict == .unreachable, "\(code) \(status)")
          let seen = StubURLProtocol.requests
          try #require(seen.count == 2, "\(code) \(status)")
          #expect(Self.hasKey(seen[0]))
          #expect(!Self.hasKey(seen[1]), "\(code) \(status)")
          #expect(seen[1].url?.absoluteString == away.address(seen[0].url!.host()!))
          #expect(seen[1].httpMethod == "GET" && seen[1].httpBody == nil)
          #expect(seen[1].value(forHTTPHeaderField: "Authorization") == nil && seen[1].value(forHTTPHeaderField: "x-api-key") == nil)
          #expect(seen[1].value(forHTTPHeaderField: "anthropic-version") == nil)
        }
      }
    }

    /// Once another server was asked the key isn't sent again: not to a third one, nor back where it was first sent,
    /// even when the request to make next has it.
    @Test(arguments: providers) func aKeyIsNotSentAgainOnceItsServerWasLeft(provider: AIProvider) async throws {
      for status in [200, 401] {
        StubURLProtocol.reset()
        StubURLProtocol.respond { r in
          func next(_ address: String) -> StubURLProtocol.Outcome {
            var n = Self.kept(r, at: address)
            n.setValue(Self.key, forHTTPHeaderField: "x-api-key")
            n.setValue("Bearer " + Self.key, forHTTPHeaderField: "Authorization")
            return .redirect(307, n)
          }
          let home = provider == .anthropicKey ? "api.anthropic.com" : "api.openai.com"
          switch r.url!.path {
          case "/v1/models": return next("https://other.example.test/second")
          case "/second": return next("https://third.example.test/third")
          case "/third": return next("https://\(home)/back")
          case "/back": return next("https://\(home)/last")
          default: return .answer(status, Data("{}".utf8), [:])
          }
        }
        let verdict = await KeyCheck.check(provider, key: Self.key, protocols: [StubURLProtocol.self])
        #expect(verdict == .unreachable)
        let seen = StubURLProtocol.requests
        #expect(seen.compactMap { $0.url?.path } == ["/v1/models", "/second", "/third", "/back", "/last"])
        #expect(seen.map { Self.hasKey($0) } == [true, false, false, false, false])
      }
    }

    /// The provider's own server redirects (another path, its name in capitals, its port in full): the key goes on and
    /// the last answer is the verdict, as ever.
    @Test(arguments: providers) func aRedirectOnTheSameServerIsFollowedAsEver(provider: AIProvider) async throws {
      let verdicts: [(status: Int, verdict: KeyVerdict)] = [(200, .ok), (401, .rejected), (403, .rejected), (503, .unreachable)]
      for (status, expected) in verdicts {
        StubURLProtocol.reset()
        StubURLProtocol.respond { r in
          let host = r.url!.host()!
          switch r.url!.path {
          case "/v1/models": return .redirect(308, Self.kept(r, at: "https://\(host)/second?page=1"))
          case "/second": return .redirect(302, Self.kept(r, at: "https://\(host.uppercased()):443/third"))
          default: return .answer(status, Data("{}".utf8), [:])
          }
        }
        let verdict = await KeyCheck.check(provider, key: Self.key, protocols: [StubURLProtocol.self])
        #expect(verdict == expected, "\(status)")
        let seen = StubURLProtocol.requests
        #expect(seen.compactMap { $0.url?.path } == ["/v1/models", "/second", "/third"])
        #expect(seen.map { Self.hasKey($0) } == [true, true, true])
      }
    }
  }
}
