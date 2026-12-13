import SwiftUI
import SuslikKit
import SuslikUI

/// What the map shows: every meeting with a place, or one person's (suslik://map/person/<id>); [meeting] picked at
/// first (suslik://map/meeting/<id>, and the captures).
struct MeetingsMapRoute: Hashable {
  var person: String?
  var meeting: String?
}

// feature: meetings.map
// iOS only: the iPhone's Meetings ▸ Map page, pushed in the Meetings tab: it loads the meetings itself and opens a
// meeting in the tab's own stack (the Mac's map is a section of its window, beside its list of places). The map and its
// card are the shared MeetingsMapView.
struct MeetingsMapScreen: View {
  let store: Store
  let route: MeetingsMapRoute
  @State private var recordings: [Recording]?
  @State private var problem: String?
  @State private var selection: String?
  @State private var opened: Recording?

  init(store: Store, route: MeetingsMapRoute = MeetingsMapRoute()) {
    self.store = store
    self.route = route
    _selection = State(initialValue: route.meeting)
  }

  var body: some View {
    let places = MapPlaces.group(MapPlaces.points(recordings ?? []))
    MeetingsMapView(places: places, selection: $selection) { id in opened = recordings?.first { $0.id == id } }
      .overlay {
        if recordings == nil, problem == nil { ProgressView() }
        else if let problem, recordings == nil {
          ContentUnavailableView("Can't load the meetings", systemImage: "map", description: Text(problem))
        } else if places.isEmpty {
          ContentUnavailableView("No Places Yet", systemImage: "map",
                                 description: Text("Meetings recorded with a place show up here."))
        }
      }
      .navigationTitle("Map")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        if !places.isEmpty {
          ToolbarItem(placement: .principal) {
            VStack(spacing: 0) {
              Text("Map").font(.headline)
              Text(MeetingsMapView.subtitle(places)).font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
      .navigationDestination(item: $opened) { MeetingScreen(store: store, recording: $0) }
      .task { await load() }
  }

  private func load() async {
    do { recordings = try await store.backend.recordings(person: route.person); problem = nil }
    catch { if recordings == nil { problem = PlainReason.of(error) } }
  }
}
