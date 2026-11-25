import Foundation
import Testing
@testable import SuslikKit

private let contractJSON = """
{"steps":[{"id":"boot","state":"done","started":1795000000,"finished":1795000060},{"id":"docker"},
 {"id":"install","state":"running","started":1795000100}],
 "failed":null,"action":null,"done":true,
 "result":{"server_url":"https://203-0-113-7.sslip.io","pair_code":"8K3M9QWZ","pair_expires":1795000900,
  "owner":{"username":"owner","password":"pw","totp_uri":"otpauth://totp/x?secret=ABC"},"graph":"on"}}
"""

private func okStatus() -> (Int, Data) { (200, Data(#"{"steps":[],"done":false}"#.utf8)) }

@Suite struct SetupStatusDecodeTests {
  @Test func decodesTheContractsExample() throws {
    let d = JSONDecoder(); d.dateDecodingStrategy = .secondsSince1970
    let s = try d.decode(SetupStatus.self, from: Data(contractJSON.utf8))
    #expect(s.steps.map(\.id) == ["boot", "docker", "install"])
    #expect(s.steps[0].state == .done)
    #expect(s.steps[0].started == Date(timeIntervalSince1970: 1795000000))
    #expect(s.steps[0].finished == Date(timeIntervalSince1970: 1795000060))
    #expect(s.steps[1].state == .pending)
    #expect(s.done)
    #expect(s.result?.serverURL == "https://203-0-113-7.sslip.io")
    #expect(s.result?.pairCode == "8K3M9QWZ")
    #expect(s.result?.pairExpires == Date(timeIntervalSince1970: 1795000900))
    #expect(s.result?.owner.totpURI == "otpauth://totp/x?secret=ABC")
    #expect(s.result?.graphOn == true)
  }

  @Test func mergeKeepsTheMacsOrderAndOwnSteps() {
    let merged = MacSteps.merge(
      local: [SetupStep(id: "runtime", state: .done), SetupStep(id: "certificate", state: .done),
              SetupStep(id: "install", state: .running)],
      remote: [SetupStep(id: "install", state: .done), SetupStep(id: "database", state: .running),
               SetupStep(id: "certificate", state: .pending), SetupStep(id: "telegram", state: .done)])
    #expect(merged.map(\.id) == MacSteps.ids)
    func state(_ id: String) -> SetupStep.State? { merged.first { $0.id == id }?.state }
    #expect(state("install") == .done)
    #expect(state("database") == .running)
    #expect(state("certificate") == .done)
    #expect(state("runtime") == .done)
    #expect(state("assistant") == .pending)
    #expect(!merged.contains { $0.id == "telegram" })
  }
}

extension StubbedNetworkTests {
  @Suite struct SetupStatusTests {
    private func client() -> SetupStatusClient {
      StubURLProtocol.reset()
      return SetupStatusClient(publicName: "suslik.tail1.ts.net", code: "SECRETCODE", protocols: [StubURLProtocol.self])
    }

    @Test func sendsTheCodeOverHTTPS() async {
      let c = client()
      StubURLProtocol.reply { _ in okStatus() }
      _ = await c.fetch()
      let r = StubURLProtocol.requests.first
      #expect(r?.url?.absoluteString == "https://suslik.tail1.ts.net/setup/status")
      #expect(r?.httpMethod == "GET")
      #expect(r?.value(forHTTPHeaderField: "X-Setup-Code") == "SECRETCODE")
    }

    @Test func fetchesAStatus() async {
      let c = client()
      StubURLProtocol.reply { _ in (200, Data(contractJSON.utf8)) }
      guard case .status(let s) = await c.fetch() else { Issue.record("not a status"); return }
      #expect(s.done && s.result?.graphOn == true)
    }

    @Test func forbiddenAndGone() async {
      let c = client()
      StubURLProtocol.reply { _ in (403, Data()) }
      #expect(await c.fetch() == .forbidden)
      StubURLProtocol.reply { _ in (410, Data()) }
      #expect(await c.fetch() == .gone)
    }

    @Test func unreachableIsNotFailure() async {
      let c = client()
      StubURLProtocol.fail(.cannotFindHost)
      guard case .unreachable(let m) = await c.fetch() else { Issue.record("expected unreachable"); return }
      #expect(!m.contains("SECRETCODE"))
    }

    @Test func readsAnAction() async {
      let c = client()
      let body = #"{"steps":[],"done":false,"action":{"kind":"sign-in","provider":"claude-subscription","url":"https://claude.ai/x","user_code":null,"needs_code":true,"expires":1795001800}}"#
      StubURLProtocol.reply { _ in (200, Data(body.utf8)) }
      guard case .status(let s) = await c.fetch() else { Issue.record("not a status"); return }
      #expect(s.action?.kind == "sign-in")
      #expect(s.action?.provider == "claude-subscription")
      #expect(s.action?.url == URL(string: "https://claude.ai/x"))
      #expect(s.action?.userCode == nil)
      #expect(s.action?.needsCode == true)
      #expect(s.action?.expires == Date(timeIntervalSince1970: 1795001800))
    }

    @Test func postsTheSignInCodeAndRetry() async {
      let c = client()
      StubURLProtocol.reply { r in r.httpMethod == "POST" ? (204, Data()) : okStatus() }
      guard case .status = await c.sendSignInCode("abc-123") else { Issue.record("signin"); return }
      guard case .status = await c.retry() else { Issue.record("retry"); return }
      let posts = StubURLProtocol.requests.filter { $0.httpMethod == "POST" }
      #expect(posts.count == 2)
      #expect(posts[0].url?.path == "/setup/signin")
      #expect(StubURLProtocol.json(posts[0]) == ["code": "abc-123"])
      #expect(posts[1].url?.path == "/setup/retry")
      #expect(posts[1].httpBody == nil || posts[1].httpBody?.isEmpty == true)
      for p in posts { #expect(p.value(forHTTPHeaderField: "X-Setup-Code") == "SECRETCODE") }
      #expect(StubURLProtocol.requests.filter { $0.httpMethod == "GET" }.count == 2)
    }

    @Test func a409RefetchesTheStatus() async {
      let c = client()
      StubURLProtocol.reply { r in r.httpMethod == "POST" ? (409, Data("secret body".utf8)) : okStatus() }
      guard case .status = await c.retry() else { Issue.record("expected status"); return }
      #expect(StubURLProtocol.requests.filter { $0.httpMethod == "GET" }.count == 1)
    }

    @Test func otherPostAnswersAreRejected() async {
      let c = client()
      StubURLProtocol.reply { _ in (413, Data("secret body".utf8)) }
      #expect(await c.sendSignInCode("x") == .rejected(413))
      StubURLProtocol.reply { _ in (403, Data()) }
      #expect(await c.retry() == .forbidden)
      StubURLProtocol.reply { _ in (410, Data()) }
      #expect(await c.sendSignInCode("x") == .gone)
    }

    @Test func toleratesOddFieldsInsteadOfFailingTheReply() async {
      let c = client()
      let body = #"{"steps":[{"id":"install","state":"weird","started":"x"}],"done":false,"failed":{"step":"install","message":"boom","log_tail":null},"action":{"kind":"mystery","url":"not a url \u0000","expires":"soon"}}"#
      StubURLProtocol.reply { _ in (200, Data(body.utf8)) }
      guard case .status(let s) = await c.fetch() else { Issue.record("expected status"); return }
      #expect(s.steps[0].state == .pending && s.steps[0].started == nil)
      #expect(s.failed?.message == "boom" && s.failed?.logTail == "")
      #expect(s.action?.kind == "mystery" && s.action?.expires == nil)
      let bad = #"{"steps":[],"done":false,"action":"nonsense"}"#
      StubURLProtocol.reply { _ in (200, Data(bad.utf8)) }
      guard case .status(let t) = await c.fetch() else { Issue.record("expected status"); return }
      #expect(t.action == nil)
    }

    @Test func aProxyWithNothingBehindItIsUnreachable() async {
      let c = client()
      for code in [502, 503, 504] {
        StubURLProtocol.reply { _ in (code, Data("Bad Gateway".utf8)) }
        guard case .unreachable = await c.fetch() else { Issue.record("expected unreachable for \(code)"); return }
      }
      StubURLProtocol.reply { _ in (500, Data()) }
      guard case .unreadable = await c.fetch() else { Issue.record("expected unreadable for 500"); return }
    }

    @Test func anUndecodable200IsUnreadableNotUnreachable() async {
      let c = client()
      StubURLProtocol.reply { _ in (200, Data("<html>".utf8)) }
      guard case .unreadable = await c.fetch() else { Issue.record("expected unreadable"); return }
    }
  }
}
