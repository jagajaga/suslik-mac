import SwiftUI
import Testing
import UIKit
@testable import SuslikUI

// feature: agents
@MainActor @Suite(.serialized) struct AgentTaskPhoneTests {
  @Test func longTaskRemainsEditable() async throws {
    let instructions = "Check once every morning.\n\n" + String(repeating: "Include a short summary and a link to the source.\n", count: 72)
    func descendants(_ view: UIView) -> [UIView] { [view] + view.subviews.flatMap(descendants) }
    for (device, size) in LiveRoomPhoneTests.sizes {
      let window = UIWindow(frame: CGRect(origin: .zero, size: size))
      defer { window.isHidden = true }
      let editor = AgentTaskEditor(title: "Watch for updates", goal: instructions, reload: { "" }) { _, _ in }
      window.rootViewController = UIHostingController(rootView: editor)
      window.makeKeyAndVisible()
      await LiveRoomPhoneTests.settle(window)
      let text = try #require(descendants(window).compactMap { $0 as? UITextView }.first { $0.isEditable })
      #expect(text.text == instructions)
      #expect(text.bounds.height > 200 && text.bounds.width < size.width)
      #expect(text.isScrollEnabled && text.contentSize.height > text.bounds.height)
      let frame = text.convert(text.bounds, to: window)
      #expect(window.bounds.contains(frame))
      let hit = window.hitTest(CGPoint(x: frame.midX, y: frame.midY), with: nil)
      #expect(hit?.isDescendant(of: text) == true)
      // These windows are not attached to a scene, so drawHierarchy returns a transparent image.
      let image = UIGraphicsImageRenderer(bounds: window.bounds).pngData { context in
        window.layer.render(in: context.cgContext)
      }
      Testing.Attachment.record(Array(image), named: "edit-task-\(device).png")
    }
  }
}
