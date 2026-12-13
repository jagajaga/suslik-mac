import AppKit
import SuslikKit
import SuslikUI

@MainActor
extension Screenshots {
  /// The chat list's own parts, in the main run: Re-sort Chats with AI still sorting and done (feature:
  /// chats.folders.rebuild), a pinned chat marked as the place another pinned chat is dragged to (chats.pins.reorder),
  /// and a message's menu with Export and the picture it saves (chat.export).
  static func captureChatList(model: AppModel, into dir: String) async {
    guard let store = model.store else { log("chatlist: no store"); return }
    func show(_ target: String, _ wait: Double) async {
      NotificationCenter.default.post(name: .suslikShow, object: target)
      try? await Task.sleep(nanoseconds: UInt64(wait * 1e9))
    }
    let demo = store.backend as? DemoBackend
    // Re-sort: the demo's sort held, so "Running since" stays; then let go, done with its new suggestion and Review….
    await show("chats", 0.6)
    await show("chat:101", 1.0)
    await demo?.holdFoldersRebuild(true)
    Task { await store.rebuildFolders() }
    try? await Task.sleep(nanoseconds: 1_500_000_000)
    await capture(to: "\(dir)/19a-resort-running.png")
    await demo?.holdFoldersRebuild(false)
    for _ in 0..<80 where store.foldersRebuild?.isRunning == true { try? await Task.sleep(nanoseconds: 100_000_000) }
    try? await Task.sleep(nanoseconds: 800_000_000)
    await capture(to: "\(dir)/19b-resort-done.png")
    store.closeFoldersRebuild()
    // Two pinned chats, the lower one marked as the drop target of the upper one.
    var pinnedHere: Int64?
    if store.pinnedOrder.count < 2, let other = store.chats.first(where: { !$0.pinned }) {
      pinnedHere = other.id
      await store.setPinned(other.id, true)
    }
    try? await Task.sleep(nanoseconds: 800_000_000)
    let pinned = store.pinnedOrder
    if pinned.count > 1 { await show("pin-drop-preview:\(pinned[1])", 1.0) }
    await capture(to: "\(dir)/19c-pin-drop-target.png")
    await show("dismiss", 0.5)
    // The list as it was for the pictures after these.
    if let id = pinnedHere { await store.setPinned(id, false) }
    // A reply's menu (Export ▸ As Markdown… / As Picture…), then the picture As Picture… saves.
    await show("chat:102", 2.0)
    if let m = store.messages[102]?.last(where: { $0.fromBot && $0.id > 0 && !$0.text.isEmpty }) {
      if let list = ChatListController.current, let (menu, row) = list.captureMenu(messageId: m.id) {
        await captureMenu(menu, over: row, to: "\(dir)/19d-message-export-menu.png")
      }
      if let png = MessagePicture.png(m) {
        try? png.write(to: URL(fileURLWithPath: "\(dir)/19e-message-picture.png"))
      } else {
        log("chatlist: the message picture was not drawn")
      }
    } else {
      log("chatlist: no reply in chat 102")
    }
  }
}
