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
/// The map: the shared MeetingsMapView (a pin per place, the picked place's meetings over it), its meetings opening in
/// Meetings.
struct MeetingsMap: View {
  @Bindable var sections: Sections

  var body: some View {
    let places = MapPlaces.group(MapPlaces.points(sections.recordings))
    MeetingsMapView(places: places, selection: $sections.mapPlace) { id in
      NotificationCenter.default.post(name: .suslikShow, object: "meeting:\(id)")
    }
    .navigationTitle("Map")
    .navigationSubtitle(MeetingsMapView.subtitle(places))
    .task { await sections.loadMeetings() }
  }
}
