import MapKit
import SwiftUI
import Testing
import UIKit
import SuslikKit
@testable import SuslikUI

// feature: agents
@MainActor @Suite(.serialized) struct AgentLocationPhoneTests {
  @Test func aResultEndsWithAPannableMap() async throws {
    let field = try JSONDecoder().decode(AgentResults.Value.self, from: Data(
      #"{"type":"geo","lat":37.7955,"lon":-122.3937,"label":"Waterfront · Approximate location"}"#.utf8))
    let point = try #require(field.location)
    let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
    func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    for (device, size) in LiveRoomPhoneTests.sizes {
      let window = UIWindow(windowScene: scene)
      window.frame = CGRect(origin: .zero, size: size)
      defer { window.isHidden = true }
      let view = List {
        Text("History")
        AgentResultMap(locations: [point])
      }.frame(width: size.width, height: size.height)
      window.rootViewController = UIHostingController(rootView: view)
      window.isHidden = false
      await LiveRoomPhoneTests.settle(window, 1.5)
      let map = try #require(descendants(window).compactMap { $0 as? MKMapView }.first)
      #expect(map.isZoomEnabled && map.isScrollEnabled)
      #expect(map.bounds.height >= 240 && map.bounds.width >= 280)
      let center = map.convert(CGPoint(x: map.bounds.midX, y: map.bounds.midY), to: window)
      #expect(window.hitTest(center, with: nil)?.isDescendant(of: map) == true)
      #expect(map.annotations.contains { $0.coordinate.latitude == point.latitude && $0.coordinate.longitude == point.longitude })
      let image = UIGraphicsImageRenderer(bounds: window.bounds).pngData { _ in
        window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
      }
      Testing.Attachment.record(Array(image), named: "agent-map-\(device).png")
    }
  }
}
