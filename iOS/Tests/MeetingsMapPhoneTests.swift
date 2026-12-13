import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// What the iPhone's Meetings tab gained: the map (the Mac's, shared), its links, and Test Upload Speed.
@MainActor @Suite struct MeetingsMapPhoneTests {
  // feature: deeplinks
  /// suslik://map opens the map over the Meetings tab: all of it, one person's meetings, or one meeting's place.
  @Test func mapLinksOpenTheMap() {
    let m = PhoneModel()
    m.openDemo()
    m.handle(URL(string: "suslik://map")!)
    #expect(m.tabRequest == .meetings && m.mapRequest == MeetingsMapRoute())
    m.handle(URL(string: "suslik://map/meeting/rec_coffee")!)
    #expect(m.tabRequest == .meetings && m.mapRequest == MeetingsMapRoute(meeting: "rec_coffee"))
    m.handle(URL(string: "suslik://map/person/p_marcus")!)
    #expect(m.mapRequest == MeetingsMapRoute(person: "p_marcus"))
    // Not a map link: nothing for the map.
    m.mapRequest = nil
    m.handle(URL(string: "suslik://map/elsewhere/x")!)
    #expect(m.mapRequest == nil)
  }

  // feature: meetings.map
  /// The map's places are the demo's meetings with a place (the coffee meeting's among them), and a person's map has
  /// only theirs.
  @Test func theMapHasItsPlaces() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let all = try await demo.recordings()
    let places = MapPlaces.group(MapPlaces.points(all))
    #expect(places.contains { $0.points.contains { $0.id == "rec_coffee" } })
    let theirs = try await demo.recordings(person: "p_marcus")
    #expect(theirs.count <= all.count)
    #expect(MapPlaces.points(theirs).allSatisfy { p in theirs.contains { $0.id == p.id } })
  }

  // feature: meetings.speedtest
  /// Test Upload Speed: the server's page goes to the browser, not into the app.
  @Test func theSpeedTestOpensInTheBrowser() async throws {
    let m = PhoneModel()
    m.openDemo()
    let backend = try #require(m.store?.backend)
    let browsed = Browsed()
    let system = Platform.openInSystem
    Platform.openInSystem = { browsed.urls.append($0) }
    defer { Platform.openInSystem = system }
    let test = UploadSpeedTest()
    test.start(backend) { Platform.open($0) }
    for _ in 0..<200 where browsed.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(browsed.urls.first?.path == "/api/v1/meetings/speedtest")
    #expect(test.problem == nil && !test.opening)
  }
}

/// What the system was handed to open.
@MainActor private final class Browsed { var urls: [URL] = [] }
