import MapKit
import SwiftUI
import SuslikKit

// feature: meetings.map
/// The meetings map, the same on the Mac (its Map section) and the iPhone (Meetings ▸ Map): a pin per place (pins close
/// together cluster), and the picked place's meetings in a card over it; a meeting in the card opens it ([open], with its
/// recording id). [selection] is a place's id or a meeting's (a link to one meeting's place).
public struct MeetingsMapView: View {
  let places: [MapPlaces.Place]
  @Binding var selection: String?
  let open: (String) -> Void

  public init(places: [MapPlaces.Place], selection: Binding<String?>, open: @escaping (String) -> Void) {
    self.places = places
    _selection = selection
    self.open = open
  }

  /// "12 meetings in 4 places".
  public static func subtitle(_ places: [MapPlaces.Place]) -> String {
    let n = places.reduce(0) { $0 + $1.points.count }
    return String(localized: "\(n) meetings in \(places.count) places")
  }

  public var body: some View {
    let picked = places.first { $0.id == selection || $0.points.contains { $0.id == selection } }
    ClusteredMap(places: places, selection: picked?.id) { selection = $0 }
      .ignoresSafeArea(edges: .bottom)
      .overlay(alignment: .bottom) {
        if let p = picked { card(p) }
      }
  }

  private func card(_ p: MapPlaces.Place) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        VStack(alignment: .leading, spacing: 1) {
          Text(p.name).font(.headline)
          Text(p.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        Spacer()
        Button { selection = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary)
          .help("Close")
          .accessibilityLabel("Close")
      }
      Divider()
      ScrollView {
        VStack(alignment: .leading, spacing: 2) {
          ForEach(p.points) { m in
            Button { open(m.id) } label: {
              HStack {
                Text(m.emoji)
                Text(m.title).lineLimit(1)
                Spacer()
                Text(When.short(m.start)).font(.caption).foregroundStyle(.secondary)
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
              }
              .padding(.vertical, 4).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
          }
        }
      }
      .frame(maxHeight: 180)
      .fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
    .frame(maxWidth: 420)
    .glassEffect(.regular, in: .rect(cornerRadius: 16))
    // Above MapKit's own row along the bottom (the Maps mark and Legal on the left, the zoom buttons on the right),
    // which the card covered (Looks run 43967703110, 31-map at 900).
    .padding([.horizontal, .top], 16).padding(.bottom, 40)
  }
}

/// MapKit's own map view (clustering is MKMapView's: SwiftUI's Map does not cluster), the same code on both: the Mac
/// hosts it as an NSView, the iPhone as a UIView.
@MainActor struct ClusteredMap {
  let places: [MapPlaces.Place]
  let selection: String?
  let select: (String?) -> Void

  final class Pin: MKPointAnnotation {
    var placeId = ""
    var count = 1
  }

  @MainActor final class Coordinator: NSObject, MKMapViewDelegate {
    var parent: ClusteredMap
    var shown: [String] = []
    var fitted = false
    init(_ p: ClusteredMap) { parent = p }

    func mapView(_ mapView: MKMapView, viewFor annotation: MKAnnotation) -> MKAnnotationView? {
      if let cluster = annotation as? MKClusterAnnotation {
        let v = mapView.dequeueReusableAnnotationView(withIdentifier: "cluster") as? MKMarkerAnnotationView
          ?? MKMarkerAnnotationView(annotation: cluster, reuseIdentifier: "cluster")
        v.annotation = cluster
        let n = cluster.memberAnnotations.reduce(0) { $0 + (($1 as? Pin)?.count ?? 1) }
        v.glyphText = "\(n)"
        ClusteredMap.tintCluster(v)
        return v
      }
      guard let pin = annotation as? Pin else { return nil }
      let v = mapView.dequeueReusableAnnotationView(withIdentifier: "pin") as? MKMarkerAnnotationView
        ?? MKMarkerAnnotationView(annotation: pin, reuseIdentifier: "pin")
      v.annotation = pin
      v.clusteringIdentifier = "meetings"
      v.glyphText = pin.count > 1 ? "\(pin.count)" : nil
      ClusteredMap.tintPin(v, waveform: pin.count == 1)
      v.displayPriority = .required
      return v
    }

    func mapView(_ mapView: MKMapView, didSelect view: MKAnnotationView) {
      guard let annotation = view.annotation else { return }
      if let cluster = annotation as? MKClusterAnnotation {
        mapView.showAnnotations(cluster.memberAnnotations, animated: true)
        mapView.deselectAnnotation(cluster, animated: false)
        return
      }
      if let pin = annotation as? Pin { parent.select(pin.placeId) }
    }

    func mapView(_ mapView: MKMapView, didDeselect view: MKAnnotationView) {
      if let pin = view.annotation as? Pin, parent.selection == pin.placeId {
        DispatchQueue.main.async { if mapView.selectedAnnotations.isEmpty { self.parent.select(nil) } }
      }
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(self) }

  /// The map view, without its points of interest.
  func make(_ coordinator: Coordinator) -> MKMapView {
    let m = MKMapView()
    m.delegate = coordinator
    m.showsCompass = true
    m.pointOfInterestFilter = .excludingAll
    return m
  }

  /// The pins again when the places changed (fitted to them, or to the picked one), then the picked one selected.
  func update(_ m: MKMapView, _ c: Coordinator) {
    c.parent = self
    let ids = places.map(\.id)
    if ids != c.shown {
      m.removeAnnotations(m.annotations)
      m.addAnnotations(places.map { p in
        let a = Pin()
        a.coordinate = CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng)
        a.title = p.name
        a.subtitle = p.points.count == 1 ? p.points[0].title : String(localized: "\(p.points.count) meetings")
        a.placeId = p.id
        a.count = p.points.count
        return a
      })
      c.shown = ids
      c.fitted = false
    }
    if !c.fitted, !places.isEmpty {
      c.fitted = true
      if let s = selection, let p = places.first(where: { $0.id == s }) {
        m.setRegion(MKCoordinateRegion(center: CLLocationCoordinate2D(latitude: p.lat, longitude: p.lng), latitudinalMeters: 8_000, longitudinalMeters: 8_000), animated: false)
      } else {
        m.showAnnotations(m.annotations, animated: false)
      }
    }
    if let s = selection, let pin = m.annotations.compactMap({ $0 as? Pin }).first(where: { $0.placeId == s }) {
      if !m.selectedAnnotations.contains(where: { ($0 as? Pin) === pin }) {
        m.selectAnnotation(pin, animated: true)
        if !m.visibleMapRect.contains(MKMapPoint(pin.coordinate)) { m.setCenter(pin.coordinate, animated: true) }
      }
    } else if selection == nil, !m.selectedAnnotations.isEmpty {
      for a in m.selectedAnnotations { m.deselectAnnotation(a, animated: true) }
    }
  }
}

#if os(macOS)
extension ClusteredMap: NSViewRepresentable {
  func makeNSView(context: Context) -> MKMapView {
    let m = make(context.coordinator)
    m.showsZoomControls = true
    return m
  }

  func updateNSView(_ m: MKMapView, context: Context) { update(m, context.coordinator) }

  /// A cluster in the accent colour; a place red, with a waveform when it has one meeting.
  static func tintCluster(_ v: MKMarkerAnnotationView) { v.markerTintColor = .controlAccentColor }
  static func tintPin(_ v: MKMarkerAnnotationView, waveform: Bool) {
    v.glyphImage = waveform ? NSImage(systemSymbolName: "waveform", accessibilityDescription: nil) : nil
    v.markerTintColor = .systemRed
  }
}
#else
extension ClusteredMap: UIViewRepresentable {
  func makeUIView(context: Context) -> MKMapView { make(context.coordinator) }

  func updateUIView(_ m: MKMapView, context: Context) { update(m, context.coordinator) }

  /// A cluster in the accent colour; a place red, with a waveform when it has one meeting.
  static func tintCluster(_ v: MKMarkerAnnotationView) { v.markerTintColor = .tintColor }
  static func tintPin(_ v: MKMarkerAnnotationView, waveform: Bool) {
    v.glyphImage = waveform ? UIImage(systemName: "waveform") : nil
    v.markerTintColor = .systemRed
  }
}
#endif
