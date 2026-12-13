import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// Tidy Chats Now on the Mac: ⇧⌘T, the same item in the menu bar's Chat menu and in the chat list's toolbar menu, and
/// the window that hears it opens the Tidy (the demo's chats in the sheet). feature: chats.tidy_now
@MainActor @Suite struct TidyNowMenuTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static func source(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

  @Test func theShortcutIsShiftCommandT() {
    #expect(TidyNowCommand.key == "t")
    #expect(TidyNowCommand.modifiers == [.command, .shift])
  }

  /// Both menus offer the one item (its title, symbol and shortcut live once, in TidyNowButton), and nothing else in
  /// the app takes ⇧⌘T.
  @Test func bothMenusOfferTheOneItem() throws {
    let chatMenu = try Self.source("Sources/Suslik/ChatActionsUI.swift")
    let commands = try #require(chatMenu.range(of: "struct ChatCommands"))
    let menuBody = chatMenu[commands.lowerBound...]
    let end = try #require(menuBody.range(of: "CommandGroup(replacing: .textEditing)"))
    #expect(menuBody[..<end.lowerBound].contains("TidyNowButton()"), "the menu bar's Chat menu has Tidy Chats Now")
    let rootView = try Self.source("Sources/Suslik/RootView.swift")
    let toolbar = try #require(rootView.range(of: "TidyNowButton()"))
    #expect(rootView[..<toolbar.lowerBound].suffix(300).contains("Menu {"), "the chat list's toolbar menu has Tidy Chats Now")
    #expect(rootView.contains("case TidyNowCommand.target:"), "the window hears it")
    var takers: [String] = []
    for dir in ["Sources/Suslik", "Sources/SuslikUI"] {
      let files = FileManager.default.enumerator(at: Self.root.appendingPathComponent(dir), includingPropertiesForKeys: nil)
      while let f = files?.nextObject() as? URL {
        guard f.pathExtension == "swift" else { continue }
        let s = try String(contentsOf: f, encoding: .utf8)
        if s.contains(#".keyboardShortcut("t", modifiers: [.command, .shift])"#) || s.contains(#".keyboardShortcut("t", modifiers: [.shift, .command])"#) {
          takers.append(f.lastPathComponent)
        }
        if s.contains(".keyboardShortcut(TidyNowCommand.key") { takers.append("\(f.lastPathComponent) (TidyNowButton)") }
      }
    }
    #expect(takers == ["ChatActionsUI.swift (TidyNowButton)"], "⇧⌘T is Tidy Chats Now's alone: \(takers)")
  }

  /// The window's toolbar carries the chat list's menu with the item and its shortcut, and choosing it opens the Tidy:
  /// looking, then the demo's five chats to review.
  @Test func theToolbarMenuOpensTheTidy() async throws {
    _ = NSApplication.shared
    let b = DemoBackend(wordDelay: 0, organiser: true)
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: b, outbox: Outbox(url: nil))
    await store.refresh()
    // The menu posts where every menu item of the app does; this window alone answers (the demo's store is its own).
    let requests = ShowRequests(center: .default, showWindow: { nil })
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 780), styleMask: [.titled, .closable, .resizable, .fullSizeContentView],
                     backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    w.contentView = NSHostingView(rootView: RootView(store: store, requests: requests, signOut: {}))
    defer { w.close() }
    // The toolbar is SwiftUI's, made once the view is laid out in the window: waited for, not given a second.
    func item() -> (NSMenu, Int)? {
      guard let menu = Self.menu(of: (w.toolbar?.items ?? []).first { $0.label == "Chat List" }),
            let i = menu.items.firstIndex(where: { $0.title == "Tidy Chats Now" }) else { return nil }
      return (menu, i)
    }
    try await untilOrStop("the chat list's menu in the toolbar, with Tidy Chats Now") { item() != nil }
    let (menu, i) = try #require(item())
    let found = menu.items[i]
    #expect(found.keyEquivalent.lowercased() == "t")
    #expect(found.keyEquivalentModifierMask.intersection([.command, .shift, .option, .control]) == [.command, .shift])
    // Chosen until the window hears it, each time from the menu as the toolbar has it then. The toolbar is there before
    // the window listens: the item posts at once and nothing hears it (measured on the Mac builder under load: posted,
    // never heard in 30 s, 4 of 4). A fixed second was enough only on an idle Mac (runs 48833976597, 49058207954).
    // Chosen again only after 2 s and 20 turns of the main actor without a Tidy, so a choice heard late is never
    // doubled: the demo counts the one Tidy.
    var chosen = ContinuousClock.now - .seconds(10), turns = 0
    await until("the window to hear Tidy Chats Now") {
      if store.tidyNow != nil { return true }
      turns += 1
      if ContinuousClock.now - chosen > .seconds(2), turns > 20, let (menu, i) = item() {
        menu.performActionForItem(at: i)
        chosen = ContinuousClock.now
        turns = 0
      }
      return store.tidyNow != nil
    }
    await until("the Tidy to review") { store.tidyNow == .review }
    #expect(await b.organiserTidies == 1)
    #expect(store.tidyNow == .review)
    #expect(store.organiser.preview?.manual == true)
  }

  /// The menu a toolbar item of SwiftUI's carries (its menu form: what the toolbar shows when it overflows too).
  static func menu(of item: NSToolbarItem?) -> NSMenu? {
    (item as? NSMenuToolbarItem)?.menu ?? item?.menuFormRepresentation?.submenu
  }

  /// From a section (Memory, Files) the chats come back behind the sheet; a folder stays.
  @Test func theChatsAreBehindTheSheet() async throws {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"),
                      backend: DemoBackend(wordDelay: 0, organiser: true), outbox: Outbox(url: nil))
    var place = Place.files
    RootView.tidyNow(store, place: &place)
    #expect(place == .all)
    #expect(store.tidyNow == .looking)
    store.closeTidyNow()
    place = .folder(3)
    RootView.tidyNow(store, place: &place)
    #expect(place == .folder(3))
  }
}
