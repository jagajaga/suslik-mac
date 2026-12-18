import Foundation
import Testing
@testable import SuslikKit

// feature: settings.time_zone
/// The device's time zone told to the server (X-Suslik-Time-Zone), and Settings' "Time zone" row in plain words.
@Suite struct TimeZoneReportTests {
  @Test func theHeaderIsTheZonesPlace() throws {
    #expect(TimeZoneReport.value(try #require(TimeZone(identifier: "Pacific/Auckland"))) == "Pacific/Auckland")
    #expect(TimeZoneReport.value(try #require(TimeZone(identifier: "America/Denver"))) == "America/Denver")
    #expect(TimeZoneReport.value(try #require(TimeZone(identifier: "America/Argentina/Salta"))) == "America/Argentina/Salta")
  }

  @Test func noHeaderForAZoneThatIsNoPlace() throws {
    #expect(TimeZoneReport.value(try #require(TimeZone(identifier: "UTC"))) == nil)
    #expect(TimeZoneReport.value(try #require(TimeZone(identifier: "GMT"))) == nil)
    #expect(TimeZoneReport.value(try #require(TimeZone(secondsFromGMT: 3 * 3600))) == nil)
    for id in ["Etc/GMT+3", "Etc/UTC", "Pacific/", "/Auckland", "Pacific//Auckland", "Pacific/Auck land", "Pacific/Auckland\r\nX: y",
               "9/Nine", "Pacific/" + String(repeating: "a", count: 80), ""] {
      #expect(!TimeZoneReport.looksLikeAPlace(id), "\(id)")
    }
    for id in ["Pacific/Auckland", "America/Port-au-Prince", "America/North_Dakota/New_Salem"] {
      #expect(TimeZoneReport.looksLikeAPlace(id), "\(id)")
    }
  }

  /// Every request to the server's API carries the header, only there, and only for a place.
  @Test func markedOnlyForTheAPI() throws {
    let api = "https://suslik.example.test/api/v1/"
    let denver = try #require(TimeZone(identifier: "America/Denver"))
    var r = URLRequest(url: URL(string: api + "chats")!)
    TimeZoneReport.mark(&r, api: api, zone: denver)
    #expect(r.value(forHTTPHeaderField: "X-Suslik-Time-Zone") == "America/Denver")
    var other = URLRequest(url: URL(string: "https://api.example.test/v1/models")!)
    TimeZoneReport.mark(&other, api: api, zone: denver)
    #expect(other.value(forHTTPHeaderField: "X-Suslik-Time-Zone") == nil)
    var utc = URLRequest(url: URL(string: api + "chats")!)
    TimeZoneReport.mark(&utc, api: api, zone: try #require(TimeZone(identifier: "UTC")))
    #expect(utc.value(forHTTPHeaderField: "X-Suslik-Time-Zone") == nil)
  }

  static let json = #"""
  {"zone":"Pacific/Auckland","source":"device","device":{"id":7,"name":"MacBook"},"since":1765000000,"override":null,
   "automatic":{"zone":"Pacific/Auckland","source":"device","device":{"id":7,"name":"MacBook"}}}
  """#

  @Test func readsTheContractsShape() throws {
    let s = try JSONDecoder().decode(TimeZoneSetting.self, from: Data(Self.json.utf8))
    #expect(s.zone == "Pacific/Auckland")
    #expect(s.source == .device)
    #expect(s.device == TimeZoneSetting.Device(id: 7, name: "MacBook"))
    #expect(s.since == 1_765_000_000)
    #expect(s.chosen == nil)
    #expect(s.automatic == TimeZoneSetting.Automatic(zone: "Pacific/Auckland", source: .device, device: TimeZoneSetting.Device(id: 7, name: "MacBook")))
    let manual = try JSONDecoder().decode(TimeZoneSetting.self, from: Data(#"""
      {"zone":"America/Denver","source":"manual","device":null,"since":null,"override":"America/Denver",
       "automatic":{"zone":"Pacific/Auckland","source":"calendar","device":null}}
      """#.utf8))
    #expect(manual.source == .manual && manual.chosen == "America/Denver" && manual.device == nil && manual.since == nil)
    #expect(manual.automatic.source == .calendar)
    let odd = try JSONDecoder().decode(TimeZoneSetting.self, from: Data(#"{"zone":"America/Denver","source":"guess"}"#.utf8))
    #expect(odd.source == .other)
    #expect(odd.automatic.zone == "America/Denver")
  }

  @Test func whereItCameFromInPlainWords() {
    let mac = TimeZoneSetting.Device(id: 7, name: "MacBook")
    func w(_ s: TimeZoneSetting.Source, _ d: TimeZoneSetting.Device? = nil, this: Int64? = nil, kind: String = "Mac") -> String? {
      TimeZoneSetting.words(s, device: d, thisDevice: this, deviceKind: kind)
    }
    #expect(w(.device, mac, this: 7) == "from this Mac")
    #expect(w(.device, mac, this: 7, kind: "iPhone") == "from this iPhone")
    #expect(w(.device, mac, this: 9) == "from MacBook")
    #expect(w(.device, mac) == "from MacBook", "this device's id unknown: its name")
    #expect(w(.device, TimeZoneSetting.Device(id: 3, name: " ")) == "from one of your devices")
    #expect(w(.device) == "from one of your devices")
    #expect(w(.calendar) == "from your calendar")
    #expect(w(.last) == "last known")
    #expect(w(.server) == "server default")
    #expect(w(.manual) == "set by you")
    #expect(w(.other) == nil, "a word the app does not know is never shown as it came")
  }

  @Test func theRowAndTheChoiceReadAsOneLine() throws {
    let s = try JSONDecoder().decode(TimeZoneSetting.self, from: Data(Self.json.utf8))
    #expect(s.summary(thisDevice: 7, deviceKind: "Mac") == "Pacific/Auckland · from this Mac")
    #expect(s.automaticChoice(thisDevice: 7, deviceKind: "iPhone") == "Automatic (Pacific/Auckland, from this iPhone)")
    let set = TimeZoneSetting(zone: "America/North_Dakota/New_Salem", source: .manual, chosen: "America/North_Dakota/New_Salem",
                              automatic: .init(zone: "America/Denver", source: .server))
    #expect(set.summary(thisDevice: nil, deviceKind: "Mac") == "America/North Dakota/New Salem · set by you")
    #expect(set.automaticChoice(thisDevice: nil, deviceKind: "Mac") == "Automatic (America/Denver, server default)")
    let odd = TimeZoneSetting(zone: "America/Denver", source: .other, automatic: .init(zone: "America/Denver", source: .other))
    #expect(odd.summary(thisDevice: nil, deviceKind: "Mac") == "America/Denver")
    #expect(odd.automaticChoice(thisDevice: nil, deviceKind: "Mac") == "Automatic (America/Denver)")
  }
}

extension StubbedNetworkTests {
  // feature: settings.time_zone
  /// GET and PUT /api/v1/settings/time-zone as the contract says, and the header on the requests, the network stubbed.
  @Suite struct TimeZoneGatewayTests {
    func client() -> GatewayClient { GatewayClient(server: "https://suslik.example.test", token: "t", protocols: [StubURLProtocol.self]) }

    @Test func everyRequestSaysTheDevicesZone() async throws {
      StubURLProtocol.reset()
      StubURLProtocol.reply { _ in (200, Data(TimeZoneReportTests.json.utf8)) }
      _ = try await client().timeZone()
      let r = try #require(StubURLProtocol.requests.last)
      #expect(r.value(forHTTPHeaderField: TimeZoneReport.header) == TimeZoneReport.value(.autoupdatingCurrent))
    }

    @Test func readsAndSetsIt() async throws {
      StubURLProtocol.reset()
      StubURLProtocol.reply { _ in (200, Data(TimeZoneReportTests.json.utf8)) }
      let c = client()
      let s = try #require(try await c.timeZone())
      #expect(s.zone == "Pacific/Auckland")
      var r = try #require(StubURLProtocol.requests.last)
      #expect(r.url?.path == "/api/v1/settings/time-zone" && r.httpMethod == "GET")

      _ = try await c.setTimeZone("America/Denver")
      r = try #require(StubURLProtocol.requests.last)
      #expect(r.url?.path == "/api/v1/settings/time-zone" && r.httpMethod == "PUT")
      #expect(StubURLProtocol.json(r) == ["override": "America/Denver"])

      _ = try await c.setTimeZone(nil)
      r = try #require(StubURLProtocol.requests.last)
      let body = try #require(r.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] })
      #expect(body.keys.sorted() == ["override"] && body["override"] is NSNull, "automatic again: override null")
    }

    @Test func anOlderServerHasNone() async throws {
      StubURLProtocol.reset()
      StubURLProtocol.reply { _ in (404, Data(#"{"error":"Not found"}"#.utf8)) }
      #expect(try await client().timeZone() == nil)
    }

    @Test func anUnknownZoneIsRefusedInTheServersWords() async throws {
      StubURLProtocol.reset()
      StubURLProtocol.reply { _ in (400, Data(#"{"error":"Unknown time zone"}"#.utf8)) }
      await #expect(throws: GatewayError.self) { try await client().setTimeZone("Pacific/Nowhere") }
    }
  }
}
