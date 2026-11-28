import Foundation
import Testing
@testable import SuslikKit

private let id = "0b7c2f4e-1d2a-4c55-9a7e-3f1b2c3d4e5f"
private func client() -> GatewayClient {
  StubURLProtocol.reset()
  return GatewayClient(server: "https://suslik.tail1.ts.net", token: nil, protocols: [StubURLProtocol.self])
}

extension StubbedNetworkTests {
  @Suite struct PairingTests {
    @Test func pairsWithTheContractsShapes() async throws {
      let c = client()
      StubURLProtocol.reply { _ in (200, #"{"token":"t1","server_url":"https://suslik.tail1.ts.net","owner":{"name":"Ann"},"bot":{"name":"Sus"}}"#.data(using: .utf8)!) }
      let s = try await c.pair(code: "K7M2QX9P", deviceName: "Mac · Studio", deviceID: id)
      #expect(s == Session(server: "https://suslik.tail1.ts.net", token: "t1", ownerName: "Ann", botName: "Sus"))
      let r = try #require(StubURLProtocol.requests.last)
      #expect(r.url?.path == "/api/v1/pair"); #expect(r.httpMethod == "POST")
      #expect(StubURLProtocol.json(r) == ["code": "K7M2QX9P", "device_name": "Mac · Studio", "platform": "mac", "device_id": id])
      #expect(r.value(forHTTPHeaderField: "Authorization") == nil)
    }
    @Test func mapsTheContractsErrors() async {
      let c = client()
      StubURLProtocol.reply { _ in (401, #"{"code":"pair_invalid"}"#.data(using: .utf8)!) }
      await #expect(throws: PairError.invalid) { try await c.pair(code: "K7M2QX9P", deviceName: "M", deviceID: id) }
      StubURLProtocol.reply { _ in (429, #"{"code":"pair_rate_limited"}"#.data(using: .utf8)!, ["Retry-After": "120"]) }
      await #expect(throws: PairError.tooManyTries(retryAfter: 120)) { try await c.pair(code: "K7M2QX9P", deviceName: "M", deviceID: id) }
      StubURLProtocol.reply { _ in (429, Data()) }
      await #expect(throws: PairError.tooManyTries(retryAfter: 600)) { try await c.pair(code: "K7M2QX9P", deviceName: "M", deviceID: id) }
    }
    @Test func pairsAsThisPlatform() async throws {
      #expect(PairPlatform.current == "mac")   // the tests run on the Mac; the iPhone app's build says "ios"
      let c = client()
      StubURLProtocol.reply { _ in (200, #"{"token":"t1","owner":{"name":"A"},"bot":{"name":"B"}}"#.data(using: .utf8)!) }
      _ = try await c.pair(code: "K7M2QX9P", deviceName: "iPhone", deviceID: id, platform: "ios")
      #expect(StubURLProtocol.requests.count == 1)
      #expect(StubURLProtocol.json(try #require(StubURLProtocol.requests.last))?["platform"] == "ios")
    }
    // A server from before "ios" refuses it with 401 and keeps the code: the iPhone tries once more as "mac".
    @Test func anOlderServerGetsTheIPhoneAsAMac() async throws {
      let c = client()
      StubURLProtocol.reply { r in
        StubURLProtocol.json(r)?["platform"] == "mac"
          ? (200, #"{"token":"t2","owner":{"name":"A"},"bot":{"name":"B"}}"#.data(using: .utf8)!)
          : (401, #"{"code":"pair_invalid"}"#.data(using: .utf8)!)
      }
      #expect(try await c.pair(code: "K7M2QX9P", deviceName: "iPhone", deviceID: id, platform: "ios").token == "t2")
      #expect(StubURLProtocol.requests.compactMap { StubURLProtocol.json($0)?["platform"] } == ["ios", "mac"])
      let m = client()
      StubURLProtocol.reply { _ in (401, #"{"code":"pair_invalid"}"#.data(using: .utf8)!) }
      await #expect(throws: PairError.invalid) { try await m.pair(code: "K7M2QX9P", deviceName: "iPhone", deviceID: id, platform: "ios") }
      #expect(StubURLProtocol.requests.count == 2, "a wrong code: one retry, then invalid")
      _ = try? await client().pair(code: "K7M2QX9P", deviceName: "Mac", deviceID: id)
      #expect(StubURLProtocol.requests.count == 1, "the Mac does not retry")
    }
    @Test func keepsTheURLItReached() async throws {
      let c = client()
      StubURLProtocol.reply { _ in (200, #"{"token":"t","server_url":"https://other.example.com","owner":{"name":"A"},"bot":{"name":"B"}}"#.data(using: .utf8)!) }
      #expect(try await c.pair(code: "K7M2QX9P", deviceName: "M", deviceID: id).server == "https://suslik.tail1.ts.net")
    }
    @Test func mintsACode() async throws {
      StubURLProtocol.reset()
      StubURLProtocol.reply { _ in (200, #"{"pair_code":"ABCDEFGH","pair_expires":1795000900}"#.data(using: .utf8)!) }
      let c = try await GatewayClient(server: "https://a.example.com", token: "tok", protocols: [StubURLProtocol.self]).mintPairCode()
      #expect(c == PairCode(code: "ABCDEFGH", expires: Date(timeIntervalSince1970: 1795000900)))
      #expect(StubURLProtocol.requests.last?.value(forHTTPHeaderField: "Authorization") == "Bearer tok")
    }
    @Test func deviceIDIsMadeOnceAndKept() throws {
      let d = try #require(UserDefaults(suiteName: "pairing-tests-\(UUID().uuidString)"))
      let a = DeviceID.current(d)
      #expect(UUID(uuidString: a) != nil)
      #expect(DeviceID.current(d) == a)
    }
  }
}
