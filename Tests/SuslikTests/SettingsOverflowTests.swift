import AppKit
import Testing
@testable import Suslik

/// Every Settings tab can be picked from the toolbar's » when it does not fit the window. SwiftUI's settings toolbar
/// gives each tab an item whose click picks it (an action and a target) but a menu item for the » with no action, and
/// sets a new such menu item on every update; so the tabs in the » were grey (the owner, on Connections, could not open
/// Secrets, Backups, Tools, Updates or Advanced). Here a toolbar made as SwiftUI's is (measured in the app on the Mac
/// builder: AppKitToolbarItem, action updateSelection:, menu form without one); a test's session has no window server,
/// so SwiftUI makes no toolbar of its own here. feature: settings
@MainActor @Suite struct SettingsOverflowTests {
  /// SwiftUI's part: a click on a tab's item picks its tab.
  @MainActor final class Tabs: NSObject, NSToolbarDelegate {
    let ids = SettingsTab.allCases.map { NSToolbarItem.Identifier($0.rawValue) }
    func toolbar(_ toolbar: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar: Bool) -> NSToolbarItem? {
      let item = NSToolbarItem(itemIdentifier: id)
      item.label = id.rawValue
      item.target = self
      item.action = #selector(updateSelection(_:))
      item.menuFormRepresentation = NSMenuItem(title: id.rawValue, action: nil, keyEquivalent: "")
      return item
    }
    func toolbarDefaultItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { ids }
    func toolbarAllowedItemIdentifiers(_ toolbar: NSToolbar) -> [NSToolbarItem.Identifier] { ids }
    @objc func updateSelection(_ sender: Any?) {
      guard let item = sender as? NSToolbarItem, let tab = SettingsTab(rawValue: item.itemIdentifier.rawValue) else { return }
      SettingsRouter.shared.tab = tab
    }
  }

  /// [item]'s menu item in the », clicked; whether that picked its tab.
  static func pick(_ item: NSToolbarItem) -> Bool {
    let tab = SettingsTab(rawValue: item.itemIdentifier.rawValue)!
    SettingsRouter.shared.tab = tab == .account ? .general : .account
    guard let menu = item.menuFormRepresentation, let action = menu.action,
          NSApp.target(forAction: action, to: menu.target, from: menu) != nil else { return false }
    NSApp.sendAction(action, to: menu.target, from: menu)
    return SettingsRouter.shared.tab == tab
  }

  @Test func everyTabCanBePickedFromTheOverflowMenu() async throws {
    _ = NSApplication.shared
    SettingsOverflow.install()
    let tabs = Tabs()
    let toolbar = NSToolbar(identifier: "settings-overflow-test")
    toolbar.delegate = tabs
    for (i, id) in tabs.ids.enumerated() { toolbar.insertItem(withItemIdentifier: id, at: i) }
    defer { SettingsRouter.shared.tab = .account }
    // (SwiftUI sets the item's menu form after adding it: mended a moment later too.)
    try await Task.sleep(nanoseconds: 100_000_000)
    #expect(toolbar.items.count == SettingsTab.allCases.count)
    for item in toolbar.items {
      #expect(Self.pick(item), "\(item.itemIdentifier.rawValue): grey or picks nothing in the »")
      // SwiftUI's next update: a new menu item without an action, again.
      item.menuFormRepresentation = NSMenuItem(title: item.label, action: nil, keyEquivalent: "")
      #expect(Self.pick(item), "\(item.itemIdentifier.rawValue): grey in the » after SwiftUI's update")
    }
  }

  /// An item that does nothing when clicked keeps its menu form as it is (the main window's toolbar).
  @Test func anItemWithoutAnActionIsLeftAlone() {
    let item = NSToolbarItem(itemIdentifier: .init("search"))
    let menu = NSMenuItem(title: "Search", action: nil, keyEquivalent: "")
    item.menuFormRepresentation = menu
    SettingsOverflow.mend(item)
    #expect(item.menuFormRepresentation === menu)
  }
}
