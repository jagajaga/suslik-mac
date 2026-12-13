import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// `SUSLIK_SNAPSHOTS=DIR swift test --filter paletteSnapshots`: the ⌘K palette drawn offscreen (ImageRenderer: no window
/// server, so no glass and no live text field) over the demo's answers, light and dark, to look at without a screen
/// session. feature: search.universal
@MainActor @Suite struct SearchPaletteSnapshotTests {
  @Test func paletteSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    // "vfhrec" is "маркус" on a US keyboard: the US and Russian layouts whatever this Mac has enabled.
    let demo = DemoBackend(wordDelay: 0, keyboard: KeyboardLayouts(ids: ["com.apple.keylayout.US", "com.apple.keylayout.Russian"]))
    for (query, name) in [("sample", "results"), ("fundation", "typo"), ("type:meeting from:jan", "chips"), ("vfhrec", "layout"), ("semester", "moment")] {
      let model = SearchPaletteModel(backend: demo, history: nil)
      model.debounce = 0
      model.query = query
      await model.settle()
      model.move(1)
      for (scheme, look) in [(ColorScheme.light, "light"), (.dark, "dark")] {
        // The rows as the list shows them (ImageRenderer draws no ScrollView content).
        let rows = model.rows
        let view = VStack(alignment: .leading, spacing: 0) {
          ForEach(rows) { row in
            switch row {
            case .header(let g): Text(GroupLook.title(g.type, fallback: g.title)).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 18).padding(.top, 10).padding(.bottom, 3)
            case .topHit(let i), .item(_, let i):
              ResultRow(item: i, hint: model.results?.hint(for: i), selected: model.selected == row.id, big: { if case .topHit = row { true } else { false } }(),
                        click: {}, openMoment: {})
            case .more(let g): Text("Show all \(g.total)").foregroundStyle(Color.accentColor).padding(.leading, 58).padding(.vertical, 6)
            default: EmptyView()
            }
          }
        }
        .frame(width: 680, alignment: .topLeading)
        .padding(.vertical, 8)
        .background(scheme == .dark ? Color(white: 0.16) : Color(white: 0.96))
        .environment(\.colorScheme, scheme)
        let r = ImageRenderer(content: view)
        r.scale = 2
        guard let image = r.cgImage else { continue }
        let rep = NSBitmapImageRep(cgImage: image)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/palette-\(name)-\(look).png"))
      }
    }
  }
}
