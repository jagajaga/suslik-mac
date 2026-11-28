import MapKit
import SwiftUI
import SuslikKit
import SuslikUI

/// The places meetings happened, newest first ("N meetings"), as Photos lists its places.
struct PlacesList: View {
  @Bindable var sections: Sections
  @State private var search = ""

  var body: some View {
    let places = MapPlaces.group(MapPlaces.points(sections.recordings)).filter { p in
      search.isEmpty || p.label.localizedCaseInsensitiveContains(search) || p.points.contains { $0.title.localizedCaseInsensitiveContains(search) }
    }
    List(selection: $sections.mapPlace) {
      ForEach(places) { p in
        Label {
          VStack(alignment: .leading, spacing: 1) {
            Text(p.name).lineLimit(1)
            Text([p.area, String(localized: "\(p.points.count) meetings")].compactMap { $0 }.joined(separator: " · "))
              .font(.caption).foregroundStyle(.secondary).lineLimit(1)
          }
        } icon: { Image(systemName: "mappin.circle.fill").foregroundStyle(.red) }
        .tag(p.id)
      }
    }
    .listStyle(.sidebar)
    .overlay {
      if places.isEmpty {
        if sections.meetingsFresh.problem != nil, sections.recordings.isEmpty {
          LoadProblemView(freshness: sections.meetingsFresh, title: "Can't load the meetings", icon: "map")
        }
        else if sections.meetingsLoaded { ContentUnavailableView(search.isEmpty ? "No places yet" : "Nothing found", systemImage: "map") }
        else { ProgressView() }
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search Places")
    .task { await sections.loadMeetings() }
  }
}

// feature: meetings.map
/// The map: a pin per place (pins close together cluster), the picked place's meetings over it.
struct MeetingsMap: View {
  @Bindable var sections: Sections

  var body: some View {
    let places = MapPlaces.group(MapPlaces.points(sections.recordings))
    let picked = places.first { $0.id == sections.mapPlace || $0.points.contains { $0.id == sections.mapPlace } }
    ClusteredMap(places: places, selection: picked?.id) { sections.mapPlace = $0 }
      .ignoresSafeArea(edges: .bottom)
      .overlay(alignment: .bottom) {
        if let p = picked {
          VStack(alignment: .leading, spacing: 8) {
            HStack {
              VStack(alignment: .leading, spacing: 1) {
                Text(p.name).font(.headline)
                Text(p.label).font(.caption).foregroundStyle(.secondary).lineLimit(1)
              }
              Spacer()
              Button { sections.mapPlace = nil } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless).foregroundStyle(.secondary)
                .help("Close")
            }
            Divider()
            ScrollView {
              VStack(alignment: .leading, spacing: 2) {
                ForEach(p.points) { m in
                  Button { NotificationCenter.default.post(name: .suslikShow, object: "meeting:\(m.id)") } label: {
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
      .navigationTitle("Map")
      .navigationSubtitle(subtitle(places))
      .task { await sections.loadMeetings() }
  }

  private func subtitle(_ places: [MapPlaces.Place]) -> String {
    let n = places.reduce(0) { $0 + $1.points.count }
    return String(localized: "\(n) meetings in \(places.count) places")
  }
}

/// MapKit's own map (clustering is AppKit's MKMapView: SwiftUI's Map does not cluster).
struct ClusteredMap: NSViewRepresentable {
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
        v.markerTintColor = .controlAccentColor
        return v
      }
      guard let pin = annotation as? Pin else { return nil }
      let v = mapView.dequeueReusableAnnotationView(withIdentifier: "pin") as? MKMarkerAnnotationView
        ?? MKMarkerAnnotationView(annotation: pin, reuseIdentifier: "pin")
      v.annotation = pin
      v.clusteringIdentifier = "meetings"
      v.glyphText = pin.count > 1 ? "\(pin.count)" : nil
      v.glyphImage = pin.count > 1 ? nil : NSImage(systemSymbolName: "waveform", accessibilityDescription: nil)
      v.markerTintColor = .systemRed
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

  func makeNSView(context: Context) -> MKMapView {
    let m = MKMapView()
    m.delegate = context.coordinator
    m.showsCompass = true
    m.showsZoomControls = true
    m.pointOfInterestFilter = .excludingAll
    return m
  }

  func updateNSView(_ m: MKMapView, context: Context) {
    let c = context.coordinator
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
