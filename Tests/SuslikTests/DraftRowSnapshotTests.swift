import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// `SUSLIK_SNAPSHOTS=DIR swift test --filter draftRowSnapshots`: chat rows with a draft from another device (typed text
/// with a mention, a reply only, pending comments only), drawn offscreen at a narrow and a wide sidebar, light and dark.
/// feature: chats.sync.drafts
@MainActor @Suite struct DraftRowSnapshotTests {
  @Test func draftRowSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    _ = NSApplication.shared
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await store.refresh()
    store.applyRemoteDraft(RemoteDraft(chatId: 102, text: "ask @Greg Smith whether the sample can start in December",
                                       mentions: [Mention(ref: "person:p_1", label: "Greg Smith", offset: 4, length: 11)], updatedAt: 1))
    store.applyRemoteDraft(RemoteDraft(chatId: 104, replyTo: ReplyTo(messageId: 1), updatedAt: 1))
    store.applyRemoteDraft(RemoteDraft(chatId: 105, comments: [
      RemoteComment(TextComment(chatId: 105, messageId: 1, quote: "Thursday: dentist at 9, then the report", text: "move the dentist", messageDate: 0, fromBot: true)),
      RemoteComment(TextComment(chatId: 105, messageId: 1, quote: "the report", text: "due Friday?", messageDate: 0, fromBot: true)),
    ], updatedAt: 1))
    let rows = VStack(alignment: .leading, spacing: 10) {
      ForEach([101, 102, 104, 105] as [Int64], id: \.self) { id in
        if let chat = store.chat(id) { ChatRow(chat: chat, typing: false, draft: store.listDraft(id)) }
      }
    }.padding(10)
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [260, 380] as [CGFloat] {
        try write(rows, width: width, look: look, to: "\(dir)/draft-rows-\(Int(width))-\(name).png")
      }
    }
    #expect(store.listDraft(102)?.preview.hasPrefix("ask @Greg Smith") == true)
    #expect(store.listDraft(105)?.preview == "2 comments: move the dentist · due Friday?")
  }

  private func write(_ view: some View, width: CGFloat, look: NSAppearance.Name, to path: String) throws {
    let size = NSSize(width: width, height: 300)
    let window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = NSAppearance(named: look)
    let host = NSHostingView(rootView: view.frame(width: width, height: 300, alignment: .top).background(Color(nsColor: .windowBackgroundColor))
      .environment(\.colorScheme, look == .darkAqua ? .dark : .light))
    host.frame = NSRect(origin: .zero, size: size)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    window.displayIfNeeded()
    guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
    host.cacheDisplay(in: host.bounds, to: rep)
    try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
  }
}
