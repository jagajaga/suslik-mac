import AppKit
import SwiftUI
import Testing
@testable import SuslikKit
@testable import SuslikUI

// feature: agents
@MainActor @Suite struct PersonalAgentsSnapshotTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

  @Test(arguments: ["cards-listings", "tracker-table-fares", "checklist-tasks"])
  func results(_ name: String) throws {
    let path = Self.root.appendingPathComponent("Tests/SuslikKitTests/Fixtures/agents/v1/fixtures/\(name).json")
    let bundle = try JSONDecoder().decode(AgentResults.self, from: Data(contentsOf: path))
    if let folder = ProcessInfo.processInfo.environment["SUSLIK_MEDIA_FIXTURES"] {
      let items = (bundle.items ?? []).flatMap { $0.gallery(bundle.agent) }
      for (index, item) in items.enumerated() {
        let path = URL(fileURLWithPath: folder).appendingPathComponent("\(index).jpg")
        let source = try #require(CGImageSourceCreateWithURL(path as CFURL, nil))
        GalleryThumbnails.store(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), for: item)
      }
    }
    for width in [320, 570] {
      for scheme in [ColorScheme.light, .dark] {
        let view = VStack(alignment: .leading, spacing: 12) {
          ForEach(bundle.items ?? []) { item in
            MediaGallery(items: item.gallery(bundle.agent))
            AgentCard(agent: bundle.agent, item: item)
            AgentActionBar(agent: bundle.agent, item: item, show: {}, compare: {}, perform: { _ in })
            Divider()
          }
        }.padding().frame(width: CGFloat(width)).background(.background).environment(\.colorScheme, scheme)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == 2 * width)
        #expect(image.height > 200)
        if let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] {
          let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
          try png.write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name)-\(width)-\(scheme).png"))
        }
      }
    }
  }

  @Test func onlyTheActionBarBuildsResultButtons() throws {
    let path = Self.root.appendingPathComponent("Sources/SuslikUI/PersonalAgents.swift")
    let source = try String(contentsOf: path, encoding: .utf8)
    let pieces = source.components(separatedBy: "struct AgentActionBar:")
    #expect(pieces.count == 2)
    #expect(pieces[0].contains("AgentActionBar(agent:"))
    #expect(!pieces[0].contains("Button(action.label"))
    #expect(!pieces[0].contains("Link(action.label"))
  }
}
