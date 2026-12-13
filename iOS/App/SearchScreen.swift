import SwiftUI
import SuslikKit
import SuslikUI

/// A meeting a search result opened, by its id (its page loads it).
struct MeetingRoute: Hashable {
  let id: String
  /// A moment in its transcript: the page opens on the transcript.
  var moment = false
}

// feature: search.universal
// iOS only: the Search tab (iOS's own search tab, its field at the bottom) around the Mac's results: SuslikUI's
// FindResultsList with its one ResultRow, its filter chips, the same model (SearchPaletteModel, as the Mac's middle
// column: this phone's chats whose titles match first, then the server's groups) and the same history. A tap opens the
// result where it lives on the iPhone (PhoneRoot.openFound).
struct SearchScreen: View {
  let store: Store
  @Bindable var model: SearchPaletteModel
  let open: (FindItem, _ moment: Bool) -> Void

  var body: some View {
    VStack(spacing: 0) {
      if !model.chips.isEmpty {
        FindChipsBar(model: model, compact: true).padding(.vertical, 6)
        Divider()
      }
      FindResultsList(model: model, store: store, compact: true, click: { row in
        if let item = row.item { open(item, item.moment != nil) }
      }, open: open)
    }
    .searchable(text: $model.query, prompt: "People, chats, meetings, notes, files")
    .autocorrectionDisabled()
    .navigationTitle("Search")
    .navigationBarTitleDisplayMode(.inline)
  }
}

// iOS only: a meeting opened by its id (a search result carries only the id; the iPhone's page takes the recording).
struct MeetingLoader: View {
  let store: Store
  let route: MeetingRoute
  @State private var recording: Recording?
  @State private var problem: String?

  var body: some View {
    Group {
      if let recording {
        MeetingScreen(store: store, recording: recording, tab: route.moment ? .transcript : .summary)
      } else if let problem {
        ContentUnavailableView(problem, systemImage: "waveform")
      } else {
        ProgressView()
      }
    }
    .task(id: route) {
      do {
        recording = try await store.backend.recordings().first { $0.id == route.id }
        if recording == nil { problem = String(localized: "This meeting is no longer there.") }
      } catch { problem = PlainReason.of(error) }
    }
  }
}
