import Foundation
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// What the Mac's Meetings gained beside the iPhone's: a meeting's summary shared as text, the map and the upload speed
/// test, each one shared piece both apps use.
@MainActor @Suite struct MeetingsSharedPartsTests {
  static func sections() -> Sections {
    Sections(store: Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil)))
  }

  // feature: meetings.share_summary
  /// Share Summary as Text… opens the share sheet on one meeting, as text, and what it shares is the iPhone's text: the
  /// summary in Markdown, no transcript.
  @Test func theSummaryAsText() async throws {
    let sections = Self.sections()
    MeetingExportUI.shareSummary("rec_coffee", sections: sections)
    let r = try #require(sections.exportRequest)
    #expect(r.ids == ["rec_coffee"] && r.action == .share && r.text)
    let d = try await sections.detail("rec_coffee")
    let text = MeetingExportUI.text(d, content: .summary)
    #expect(text == MeetingExport.markdown(d, content: .summary))
    #expect(text.hasPrefix("# Coffee with Jan\n"))
    #expect(text.contains("Jan joins if item 1 starts before March"))
    #expect(!text.contains("## Transcript"))
    // The other shares are files, as before.
    MeetingExportUI.share(["rec_coffee"], sections: sections)
    #expect(sections.exportRequest?.text == false)
  }

  /// The apps' own code (the Mac's and the iPhone's), file name → text.
  static func apps() throws -> [String: String] { try MeetingPageGuardTests.apps() }

  // feature: meetings.map
  /// One map: both apps draw the shared MeetingsMapView, and neither hosts MapKit's view itself.
  @Test func oneMap() throws {
    let apps = try Self.apps()
    let mac = try #require(apps["Sources/Suslik/MapView.swift"])
    let phone = try #require(apps["iOS/App/MeetingsMapScreen.swift"])
    #expect(mac.contains("MeetingsMapView("), "the Mac's map is not the shared one")
    #expect(phone.contains("MeetingsMapView("), "the iPhone's map is not the shared one")
    for (path, text) in apps {
      #expect(!text.contains("MKMapView"), "\(path) hosts a map of its own")
    }
  }

  // feature: meetings.map
  /// The map's places come from the meetings with a place, the demo's coffee meeting among them.
  @Test func theMapHasTheDemosPlaces() async throws {
    let sections = Self.sections()
    await sections.loadMeetings()
    let places = MapPlaces.group(MapPlaces.points(sections.recordings))
    #expect(places.contains { $0.points.contains { $0.id == "rec_coffee" } })
    #expect(MeetingsMapView.subtitle(places).contains("\(places.count)"))
  }

  // feature: meetings.speedtest
  /// One Test Upload Speed: both apps show the shared button.
  @Test func oneSpeedTest() throws {
    let apps = try Self.apps()
    let mac = try #require(apps["Sources/Suslik/MeetingsView.swift"])
    let phone = try #require(apps["iOS/App/PlacesScreens.swift"])
    #expect(mac.contains("SpeedTestButton("), "the Mac's Meetings has no shared Test Upload Speed")
    #expect(phone.contains("SpeedTestButton("), "the iPhone's Meetings has no shared Test Upload Speed")
  }
}
