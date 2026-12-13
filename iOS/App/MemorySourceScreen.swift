import SwiftUI
import SuslikKit
import SuslikUI

/// A source's page, opened from the Memory screen's list of sources.
struct MemorySourceRoute: Hashable { let id: String }

// feature: memory.sources, memory.sources.settings
// iOS only: the loader that pushes a source's page; the page itself is the Mac's (SuslikUI's MemorySourceSheet, pushed):
// its state and why, feeding with from-date, priority and Feed Now, its backup or sync, what it includes, its sign-in,
// a Timeline export, notes, and Remove from Memory. Every time is this phone's own (the server sends unix times).
struct MemorySourceScreen: View {
  let store: Store
  let id: String
  var openConnections: () -> Void = {}
  @State private var editor: MemorySourceEditor?
  @State private var problem: String?

  var body: some View {
    Group {
      if let e = editor {
        MemorySourceSheet(editor: e, upload: { url in _ = try await store.backend.upload(fileURL: url, mimeType: "application/json") },
                          pushed: true, openConnection: { _ in openConnections() }, close: {})
      } else if let problem {
        ContentUnavailableView(problem, systemImage: "exclamationmark.triangle")
      } else {
        ProgressView()
      }
    }
    // The captures' "-scroll end": the page's end (Remove from Memory).
    .defaultScrollAnchor(PhoneLaunch.current.scrollEnd ? .bottom : nil)
    .task { await load() }
  }

  private func load() async {
    do {
      let s = try await store.backend.memorySource(id)
      editor = MemorySourceEditor(source: s, backend: store.backend)
    } catch {
      problem = PlainReason.of(error)
    }
  }
}
