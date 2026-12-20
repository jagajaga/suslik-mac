import MapKit
import SwiftUI
import SuslikKit

// feature: agents
struct AgentResultMap: View {
  let locations: [AgentResults.Location]
  @State private var camera: MapCameraPosition

  init(locations: [AgentResults.Location]) {
    self.locations = locations
    _camera = State(initialValue: Self.fit(locations))
  }

  // MapKit fits multiple markers. Start a single pin at walking scale.
  static func fit(_ locations: [AgentResults.Location]) -> MapCameraPosition {
    guard locations.count == 1, let point = locations.first else { return .automatic }
    return .region(MKCoordinateRegion(center: point.coordinate, latitudinalMeters: 950, longitudinalMeters: 950))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Label("Map", systemImage: "map").font(.headline)
        Spacer()
        Button("Center map", systemImage: "scope") {
          withAnimation { camera = Self.fit(locations) }
        }.buttonStyle(.borderless)
      }
      ForEach(locations, id: \.self) { point in
        Text(point.label).font(.callout).foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
      }
      Map(position: $camera, interactionModes: [.pan, .zoom]) {
        ForEach(locations, id: \.self) { point in
          Annotation(point.label, coordinate: point.coordinate, anchor: .bottom) {
            Image(systemName: "mappin.circle.fill")
              .font(.largeTitle).symbolRenderingMode(.palette)
              .foregroundStyle(.white, .red)
              .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
          }
        }
      }
      .mapControls {
        #if os(macOS)
        MapZoomStepper()
        #endif
        MapScaleView()
      }
      .frame(height: 270)
      .clipShape(.rect(cornerRadius: 12))
    }
    .padding(.vertical, 8)
  }
}

private extension AgentResults.Location {
  var coordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }
}
