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
          AgentResultList(bundle: bundle, show: { _ in }) { item in
            AgentActionBar(agent: bundle.agent, item: item, show: {}, compare: {}, perform: { _ in })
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

  @Test func unverifiedAndRejected() throws {
    let source = Self.root.appendingPathComponent("Tests/SuslikKitTests/Fixtures/agents/v1/fixtures/cards-listings.json")
    var raw = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: source)) as? [String: Any])
    var items = try #require(raw["items"] as? [[String: Any]])
    var fields = try #require(items[1]["fields"] as? [String: Any])
    fields["area"] = ["type": "number", "value": 68]
    fields["rooms"] = ["type": "text", "value": "Three rooms, two bedrooms"]
    items[1]["fields"] = fields
    items[1]["match"] = false
    items[0]["status"] = "rejected"
    raw["items"] = items
    let bundle = try JSONDecoder().decode(AgentResults.self, from: JSONSerialization.data(withJSONObject: raw))
    #expect(bundle.activeItems.count == 1)
    #expect(bundle.rejectedItems.count == 1)
    let lead = try #require(bundle.activeItems.first)
    #expect(lead.match == false)
    #expect(lead.unread == true)
    #expect(lead.display("area", in: bundle.agent) == "68 m²")
    #expect(bundle.rejectedItems.first?.display("area", in: bundle.agent) == "54 m²")
    var sample = bundle
    if let file = ProcessInfo.processInfo.environment["SUSLIK_RESULT_FIXTURE"] {
      sample = try JSONDecoder().decode(AgentResults.self, from: Data(contentsOf: URL(fileURLWithPath: file)))
    }
    if let folder = ProcessInfo.processInfo.environment["SUSLIK_MEDIA_FIXTURES"] {
      for (i, media) in (sample.activeItems.first?.gallery(sample.agent) ?? []).prefix(3).enumerated() {
        let path = URL(fileURLWithPath: folder).appendingPathComponent("\(i).jpg")
        let source = try #require(CGImageSourceCreateWithURL(path as CFURL, nil))
        GalleryThumbnails.store(try #require(CGImageSourceCreateImageAtIndex(source, 0, nil)), for: media)
      }
    }
    for width in [320, 570] {
      for scheme in [ColorScheme.light, .dark] {
        try snapshot("leads", width, scheme) {
          VStack(spacing: 14) {
            AgentResultList(bundle: sample, show: { _ in }) { item in
              AgentActionBar(agent: sample.agent, item: item, show: {}, compare: {}, perform: { _ in })
            }
          }
        }
      }
    }
  }

  @Test func overviewAndLiveActivity() throws {
    let dir = Self.root.appendingPathComponent("Tests/SuslikKitTests/Fixtures/agents/v1/fixtures")
    let data = try Data(contentsOf: dir.appendingPathComponent("cards-listings.json"))
    var raw = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var earlier = try #require(raw["agent"] as? [String: Any])
    earlier["id"] = "previous"
    earlier["title"] = "Homes near the station"
    raw["revisions"] = [earlier]
    raw["workers"] = [
      ["id": "root", "title": "Check listings", "status": "running", "stepCount": 8],
      ["id": "map", "parentId": "root", "title": "Check walking distances to the station", "status": "running",
       "step": ["label": "Comparing routes"], "stepCount": 3],
      ["id": "prices", "parentId": "root", "title": "Compare prices", "status": "done", "stepCount": 2],
    ] as [[String: Any]]
    let bundle = try JSONDecoder().decode(AgentResults.self, from: JSONSerialization.data(withJSONObject: raw))
    let other = try JSONDecoder().decode(AgentResults.self, from: Data(contentsOf: dir.appendingPathComponent("tracker-table-fares.json")))
    for width in [320, 570] {
      for scheme in [ColorScheme.light, .dark] {
        try snapshot("index", width, scheme) {
          VStack(spacing: 10) {
            AgentIndexRow(agent: bundle.agent)
            AgentIndexRow(agent: other.agent)
          }
        }
        try snapshot("activity", width, scheme) {
          AgentActivity(bundle: bundle, showResult: { _ in }, undo: { _ in })
        }
        var agent = try #require(raw["agent"] as? [String: Any])
        agent["goal"] = String(String(repeating: bundle.agent.goal + " ", count: 40).prefix(3500))
        raw["agent"] = agent
        let long = try JSONDecoder().decode(AgentResults.self, from: JSONSerialization.data(withJSONObject: raw))
        #expect(long.agent.goal.count == 3500)
        #expect(AgentGoal(text: long.agent.goal).needsDisclosure)
        #expect(!AgentGoal(text: "Watch for changes").needsDisclosure)
        try snapshot("info", width, scheme) {
          AgentInfo(bundle: long, readOnly: false, edit: {}, delete: {}) { _ in }
        }
        let goal = AgentGoal(text: long.agent.goal).frame(width: CGFloat(width - 52))
        let goalImage = try #require(ImageRenderer(content: goal).cgImage)
        #expect(goalImage.height < 130)
      }
    }
  }

  private func snapshot<Content: View>(_ name: String, _ width: Int, _ scheme: ColorScheme,
                                       @ViewBuilder content: () -> Content) throws {
    let view = content().padding(12).frame(width: CGFloat(width)).background(.background).environment(\.colorScheme, scheme)
    let renderer = ImageRenderer(content: view)
    renderer.scale = 2
    let image = try #require(renderer.cgImage)
    #expect(image.width == 2 * width)
    #expect(image.height > 200)
    if let folder = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] {
      let png = try #require(NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]))
      try png.write(to: URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(width)-\(scheme).png"))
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

extension PersonalAgentsSnapshotTests {
  @Test func concurrentEditsKeepTheDraftUntilTheOwnerChooses() {
    var draft = AgentTaskDraft("Original task")
    #expect(!draft.canSave)
    draft.text = "  \n  "
    #expect(!draft.canSave)
    draft.text = String(repeating: "🌊", count: 4000)
    #expect(draft.canSave)
    draft.text += "!"
    #expect(draft.tooLong)
    #expect(!draft.canSave)
    let edits = "First line\n\nSecond line"
    draft.text = edits
    draft.latest = "New task"
    #expect(!draft.canSave)
    #expect(draft.original == "Original task")
    draft.reviewLatest(keepEdits: true)
    #expect(draft.original == "New task")
    #expect(draft.canSave && draft.goal == edits)
    draft.latest = "Another change"
    draft.reviewLatest(keepEdits: false)
    #expect(!draft.canSave && draft.text == "Another change")
  }

  @Test func taskEditor() async throws {
    let instructions = "Check once every morning.\n\n" + String(repeating: "Include a short summary and a link to the source.\n", count: 72)
    for width in [460, 680] {
      let editor = AgentTaskEditor(title: "Watch for updates", goal: instructions, reload: { "" }) { _, _ in }
      let image = await Offscreen.draw(editor, size: NSSize(width: width, height: 480), look: width == 460 ? .aqua : .darkAqua)
      let rep = try #require(image)
      #expect(Offscreen.ink(rep, in: CGRect(x: 24, y: 120, width: 280, height: 220)) > 0.02)
      if let folder = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] {
        try Offscreen.write(rep, "\(folder)/task-\(width).png")
      }
    }
  }

  @Test func onlyTheConfirmationDeletes() throws {
    let path = Self.root.appendingPathComponent("Sources/SuslikUI/PersonalAgents.swift")
    let source = try String(contentsOf: path, encoding: .utf8)
    #expect(source.components(separatedBy: "client.deleteAgent(").count == 2)
    #expect(source.components(separatedBy: "{ deleteAgent() }").count == 2)
    let alert = try #require(source.components(separatedBy: #".alert("Delete agent?""#).dropFirst().first)
    let actions = try #require(alert.components(separatedBy: "} message:").first)
    #expect(actions.contains("role: .cancel"))
    #expect(actions.contains("role: .destructive) { deleteAgent() }"))
  }
}
