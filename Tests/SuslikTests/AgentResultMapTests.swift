import AppKit
import MapKit
import SwiftUI
import Testing
@testable import SuslikKit
@testable import SuslikUI

// feature: agents
@MainActor @Suite struct AgentResultMapTests {
  @Test func mapEndsTheDetailAfterHistoryAndActions() throws {
    let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
      .deletingLastPathComponent().appendingPathComponent("Sources/SuslikUI/PersonalAgents.swift")
    let screen = try String(contentsOf: source, encoding: .utf8)
    let detail = try #require(screen.components(separatedBy: "MediaGallery(items: item.gallery(bundle.agent))").dropFirst().first?
      .components(separatedBy: #".navigationTitle("Result")"#).first)
    let map = try #require(detail.range(of: "AgentResultMap("))
    #expect(detail[..<map.lowerBound].contains("item.history"))
    #expect(detail[..<map.lowerBound].contains("actions(item, bundle.agent)"))
    #expect(detail[..<map.lowerBound].contains("if !locations.isEmpty"))
    #expect(detail[map.upperBound...].split(separator: "\n").dropFirst().allSatisfy {
      $0.trimmingCharacters(in: .whitespaces).allSatisfy { $0 == "}" }
    })
  }

  @Test func aLocationCentersTheMap() async throws {
    let field = try JSONDecoder().decode(AgentResults.Value.self, from: Data(
      #"{"type":"geo","lat":37.7955,"lon":-122.3937,"label":"Waterfront · Approximate location"}"#.utf8))
    let point = try #require(field.location)
    let region = try #require(AgentResultMap.fit([point]).region)
    #expect(abs(region.center.latitude - point.latitude) < 0.00001)
    #expect(abs(region.center.longitude - point.longitude) < 0.00001)
    #expect(region.span.latitudeDelta > 0 && region.span.latitudeDelta < 0.02)

    _ = NSApplication.shared
    func descendants(_ view: NSView) -> [NSView] { [view] + view.subviews.flatMap(descendants) }
    for width in [320, 570] {
      let rect = NSRect(x: 0, y: 0, width: width, height: 390)
      let window = NSWindow(contentRect: rect, styleMask: [.borderless], backing: .buffered, defer: false)
      let host = NSHostingView(rootView: AgentResultMap(locations: [point]).padding(12)
        .frame(width: rect.width, height: rect.height).background(.background))
      host.frame = rect
      window.contentView = host
      host.layoutSubtreeIfNeeded()
      let map = try #require(descendants(host).compactMap { $0 as? MKMapView }.first)
      #expect(map.isZoomEnabled && map.isScrollEnabled)
      #expect(host.bounds.contains(map.convert(map.bounds, to: host)))
      #expect(map.bounds.height >= 240 && map.bounds.width >= 280)
      for _ in 0..<40 where map.annotations.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
      #expect(map.annotations.contains { $0.coordinate.latitude == point.latitude && $0.coordinate.longitude == point.longitude })
      if let folder = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] {
        try await Task.sleep(for: .seconds(1))
        window.displayIfNeeded()
        let rep = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("agent-map-\(width).png"))
      }
    }
  }
}
