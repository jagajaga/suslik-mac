import AppKit
import SwiftUI
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

// feature: deeplinks, notes
/// A link in a reply never makes a second main window (owner: a click on "supplier-calls.csv" in a reply
/// "just opened one more suslik window with list of chats"). The link was suslik://workspace/<path>; the app handed its
/// own link to the system, the system gave it back as a URL to open, and SwiftUI answered with a new window.
///
/// What he must see: the file, in the window he clicked in, and still one window. Checked at the click itself (a real
/// press on the link's letters, through AppKit's tracking loop, at a narrow and a wide window), for every link the app
/// routes, and in the scene's declaration.
@MainActor
@Suite(.serialized) struct FileLinkTests {
  /// The reply as the bot wrote it, with the demo's path.
  static let reply = "The calls log is set up. It's in [supplier-calls.csv](suslik://workspace/research/supplier-calls.csv) and in the "
    + "Google Sheet on the shared drive. I just pushed the latest version to the Sheet."

  /// What left the app for the system, what was posted for the main window, what opened a window, while [body] ran.
  final class Spy: @unchecked Sendable {
    var system: [URL] = []
    var shown: [String] = []
    var windowsOpened = 0
    var settings = 0
  }

  static func spying(_ body: (Spy) async throws -> Void) async rethrows {
    _ = NSApplication.shared
    let spy = Spy()
    let (system, own, open, settings) = (Platform.openInSystem, Platform.openOwnLink, MainWindow.open, SettingsRouter.shared.openSettings)
    Platform.openInSystem = { spy.system.append($0) }
    Platform.openOwnLink = { DeepLinks.open($0) }
    MainWindow.open = { spy.windowsOpened += 1 }
    SettingsRouter.shared.openSettings = { spy.settings += 1 }
    let token = NotificationCenter.default.addObserver(forName: .suslikShow, object: nil, queue: nil) { n in
      if let s = n.object as? String { MainActor.assumeIsolated { spy.shown.append(s) } }
    }
    defer {
      NotificationCenter.default.removeObserver(token)
      Platform.openInSystem = system; Platform.openOwnLink = own; MainWindow.open = open; SettingsRouter.shared.openSettings = settings
    }
    try await body(spy)
  }

  /// As TableSelectionTests.press ends: an event posted and taken at once, in a mode of our own, so the stop AppKit
  /// left for the main loop ends that run instead of this test process.
  static func takeTheStop() {
    let mode = CFRunLoopMode("SuslikTestsLinkClick" as CFString)
    nonisolated(unsafe) let app = NSApp!
    for _ in 0..<2 {
      let idle = NSEvent.otherEvent(with: .applicationDefined, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0,
                                    context: nil, subtype: 0, data1: 0, data2: 0)!
      CFRunLoopPerformBlock(CFRunLoopGetMain(), mode.rawValue) {
        app.postEvent(idle, atStart: true)
        _ = app.nextEvent(matching: .applicationDefined, until: .distantPast, inMode: .default, dequeue: true)
      }
      _ = CFRunLoopRunInMode(mode, 0.05, true)
      while NSApp.nextEvent(matching: .any, until: .distantPast, inMode: .default, dequeue: true) != nil {}
    }
  }

  /// The windows a person would count: every visible one that is not a panel.
  static var windowCount: Int { NSApp.windows.filter { $0.isVisible && !($0 is NSPanel) }.count }

  // MARK: the click

  /// A press on the link's name in the reply opens the file's page in this window (Notes, the document: a table for a
  /// CSV), hands nothing to the system, and leaves as many windows as there were.
  @Test(arguments: [567, 1400] as [CGFloat]) func clickingAFileLinkOpensItHere(width: CGFloat) async throws {
    let h = ChatListTests.Harness(width: width, height: 700)
    h.window.makeKeyAndOrderFront(nil)
    defer { h.window.orderOut(nil) }
    let env = ChatEnvironment(openURL: OpenURLAction { url in ChatView.open(url) { _ in } })
    h.config.entries = Timeline.entries([Message(id: 2, chatId: ChatListTests.chat.id, role: "assistant", text: Self.reply, date: 1_800_000_100)],
                                        firstUnread: nil)
    h.list.update(h.config, actions: ChatListActions(), environment: env)
    await h.settle(count: 1)
    let row = try #require((0..<h.list.table.count).lazy.compactMap { h.list.table.viewNecessary(at: $0) as? MessageRowView }.first)
    let tv = row.textView
    #expect(tv.textStorage?.attribute(.link, at: TableSelectionTests.range(tv, "supplier-calls.csv").location, effectiveRange: nil) != nil,
            "the name is a link")
    try await Self.spying { spy in
      let before = Self.windowCount
      let p = TableSelectionTests.point(tv, "supplier-calls.csv")
      TableSelectionTests.press(h.window, from: p, to: p)
      // A link's click leaves a stop for the main run loop (AppKit's, after its tracking): taken here, in runs of the
      // loop of our own, or it ends this test process mid-test with no result.
      Self.takeTheStop()
      #expect(spy.system.isEmpty, "handed to the system (which makes a new window of it): \(spy.system)")
      #expect(spy.windowsOpened == 0)
      #expect(spy.shown == ["workspace:research/supplier-calls.csv"], "width \(width): \(spy.shown)")
      #expect(Self.windowCount == before, "width \(width): \(before) windows before the click, \(Self.windowCount) after")
    }
    // Where that target lands: the document's page in Notes, which draws the CSV as a table.
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    let s = Sections(store: store)
    #expect(s.show("workspace:research/supplier-calls.csv") == .notes)
    #expect(s.noteTarget == .workspace("research/supplier-calls.csv"))
    let note = try await store.backend.note(.workspace("research/supplier-calls.csv"))
    #expect(NotePage.parts(note) == [.workspaceLabel, .file, .table])
    #expect(note.table?.table.header.first == "date" && note.table?.total == 4)
  }

  // MARK: every route

  /// One link of every kind DeepLink parses (the switch has no default: a new kind does not compile until it is here),
  /// the links only the search hands out, a pairing link, the Google wizard's return, Settings pages, and links this
  /// version does not know (tidy, from a newer bot).
  static func kind(_ l: DeepLink) -> String {
    switch l {
    case .chats: "chats"
    case .chat: "chat"
    case .meetings: "meetings"
    case .meeting: "meeting"
    case .people: "people"
    case .person: "person"
    case .notes: "notes"
    case .note: "note"
    case .workspace: "workspace"
    case .skill: "skill"
    case .map: "map"
    case .inbox: "inbox"
    case .favourites: "favourites"
    case .asks: "asks"
    case .memory: "memory"
    case .settings: "settings"
    }
  }

  static let routes = [
    "suslik://chats", "suslik://chat/101", "suslik://chat/101?message=3", "suslik://meetings", "suslik://meeting/rec_kickoff",
    "suslik://people", "suslik://people/voices", "suslik://person/p_marcus", "suslik://notes", "suslik://note/Projects/Plan.md",
    "suslik://workspace/research/supplier-calls.csv", "suslik://note/../../../home/node/.openclaw/workspace/research/r.md",
    "suslik://skill/inbox-digest", "suslik://map", "suslik://map/person/p_marcus", "suslik://inbox", "suslik://inbox/i1",
    "suslik://favourites", "suslik://asks", "suslik://memory", "suslik://settings", "suslik://settings/devices", "suslik://settings/google-setup",
    // The search's own (SuslikLink): a file, a folder, new ones.
    "suslik://file/f1", "suslik://files", "suslik://folder/1", "suslik://folder/new", "suslik://chat/new",
    // Pairing: always asks, in the main window.
    "suslik://pair?server=https%3A%2F%2Fa.example.com&code=K7M2QX9P",
    // Not known here (the tidy-up links land later): the window, nothing else.
    "suslik://tidy", "suslik://tidy/chats", "SUSLIK://Chats",
  ]

  @Test func everyKindIsListed() {
    let kinds = Set(Self.routes.compactMap(DeepLink.init(string:)).map(Self.kind))
    #expect(kinds.count == 16, "a DeepLink kind has no link in FileLinkTests.routes: \(kinds.sorted())")
  }

  /// Every link the app routes, opened as a click or the Dock opens one: in the one main window (brought to the front),
  /// or Settings in its own; no new window, nothing handed to the system.
  @Test func everyRouteReusesTheOneWindow() async {
    final class Main: NSWindow {
      var fronted = 0
      override func makeKeyAndOrderFront(_ sender: Any?) { fronted += 1; super.makeKeyAndOrderFront(sender) }
    }
    _ = NSApplication.shared
    for other in MainWindow.windows { other.orderOut(nil) }
    let w = Main(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .resizable], backing: .buffered, defer: false)
    w.identifier = NSUserInterfaceItemIdentifier("main-AppWindow-1")
    w.isReleasedWhenClosed = false
    w.makeKeyAndOrderFront(nil)
    defer { w.orderOut(nil) }
    await Self.spying { spy in
      let before = Self.windowCount
      for r in Self.routes {
        let url = URL(string: r)!
        let (fronted, settings) = (w.fronted, spy.settings)
        Platform.open(url)
        // The app delegate's way in (the Dock, a browser, `open suslik://…`).
        AppDelegate().application(NSApp, open: [url])
        let isSettings = DeepLink(string: r).map { if case .settings = $0 { true } else { false } } ?? false
        if isSettings { #expect(spy.settings == settings + 2, "\(r): Settings") }
        else { #expect(w.fronted == fronted + 2, "\(r): the main window is brought to the front") }
        #expect(MainWindow.windows == [w], "\(r)")
      }
      #expect(spy.system.isEmpty, "handed to the system: \(spy.system)")
      #expect(spy.windowsOpened == 0, "opened \(spy.windowsOpened) new windows")
      #expect(Self.windowCount == before)
      #expect(spy.shown.contains("workspace:research/supplier-calls.csv"))
    }
  }

  /// A closed main window opens again (once) for a link; a minimised one comes back rather than a new one.
  @Test func aClosedWindowOpensOnceAMinimisedOneComesBack() async {
    await Self.spying { spy in
      for w in MainWindow.windows { w.orderOut(nil) }
      Platform.open(URL(string: "suslik://workspace/research/supplier-calls.csv")!)
      #expect(spy.windowsOpened == 1)
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 600), styleMask: [.titled, .miniaturizable], backing: .buffered, defer: false)
      w.identifier = NSUserInterfaceItemIdentifier("main-AppWindow-1")
      w.isReleasedWhenClosed = false
      w.makeKeyAndOrderFront(nil)
      defer { w.orderOut(nil) }
      #expect(MainWindow.windows == [w])
      Platform.open(URL(string: "suslik://chats")!)
      #expect(spy.windowsOpened == 1)
    }
  }

  /// Links that are not ours still go to the system (the browser), and only those.
  @Test func theWebStillOpensInTheBrowser() async {
    await Self.spying { spy in
      Platform.open(URL(string: "https://example.com/a")!)
      #expect(spy.system.map(\.absoluteString) == ["https://example.com/a"])
      // OpenURLAction.Result is not Equatable: compared as written.
      let handled = "\(OpenURLAction.Result.handled)"
      #expect("\(ChatView.open(URL(string: "https://example.com/b")!) { _ in })" != handled)
      #expect("\(ChatView.open(URL(string: "suslik://tidy")!) { _ in })" == handled)
    }
  }

  // MARK: the code

  /// The scene takes no URL events (or SwiftUI makes a window for each), and nothing in the app hands a link to the
  /// system except Platform.open (which keeps ours in the app): no NSWorkspace.open of a URL, no `.systemAction` of
  /// its own.
  @Test func nothingElseHandsALinkToTheSystem() throws {
    let app = try String(contentsOf: SelectionSummaryGuardTests.sources.appendingPathComponent("SuslikApp.swift"), encoding: .utf8)
    // Every window scene (the main WindowGroup, the setup Window...): when one declines URLs, SwiftUI hands them to the
    // next that takes them, which then opens.
    let scenes = try Regex(#"(?m)^\s*(WindowGroup|Window|UtilityWindow|DocumentGroup)\("#)
    let starts = app.matches(of: scenes).map(\.range)
    #expect(starts.count >= 2, "the main window and the setup window")
    for (i, r) in starts.enumerated() {
      let end = i + 1 < starts.count ? starts[i + 1].lowerBound : app.endIndex
      let decl = app[r.lowerBound..<end]
      #expect(decl.contains(".handlesExternalEvents(matching: [])"), "this scene takes URL events: \(decl.prefix(60))")
    }
    #expect(!app.contains(".onOpenURL"), "URLs come in through the AppDelegate only")
    var own: [String] = []
    for f in SelectionSummaryGuardTests.swiftFiles() where f.lastPathComponent != "Platform.swift" {
      for (i, l) in try String(contentsOf: f, encoding: .utf8).components(separatedBy: "\n").enumerated() {
        let code = l.components(separatedBy: "//").first ?? l
        if code.contains("NSWorkspace.shared.open(") && !code.contains("NSWorkspace.shared.open([") { own.append("\(f.lastPathComponent):\(i + 1)") }
        if code.contains("return .systemAction"), !["SystemServices.swift", "ChatView.swift"].contains(f.lastPathComponent) {
          own.append("\(f.lastPathComponent):\(i + 1)")
        }
        if code.contains("openWindow(id: \"main\")"), !code.contains("MainWindow.open =") { own.append("\(f.lastPathComponent):\(i + 1)") }
      }
    }
    #expect(own.isEmpty, "Open links with Platform.open (own links stay in the app), windows with MainWindow.show:\n\(own.joined(separator: "\n"))")
  }
}

/// The CSV's page drawn (its card and its table), in a suite of its own: drawn after a press in the same process, a page
/// never finishes drawing and the process ends quietly (TableSelectionTests' presses do it to WorkspacePageTests too).
@MainActor
@Suite struct FileLinkPageTests {
  /// Notes opened for the first time by a link keeps the linked file on the page (it put Today's note there instead:
  /// `--captures file-links`, 2026-11-27).
  @Test func theNotesListKeepsTheLinkedFile() async throws {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    let s = Sections(store: store)
    #expect(s.show("workspace:research/supplier-calls.csv") == .notes)
    _ = try #require(await Offscreen.draw(NotesList(sections: s).environment(s), size: NSSize(width: 320, height: 600), settle: 1))
    #expect(s.noteTarget == .workspace("research/supplier-calls.csv"))
    // With nothing on the page, Today's note opens as before.
    let fresh = Sections(store: store)
    _ = try #require(await Offscreen.draw(NotesList(sections: fresh).environment(fresh), size: NSSize(width: 320, height: 600), settle: 1))
    await until("Today's note on the page") { fresh.notePath != nil }
    #expect(fresh.notePath != nil)
  }

  /// The page itself: the file's card and the table under it, drawn at a narrow and a wide page.
  @Test(arguments: [480, 1220] as [CGFloat]) func theCSVIsDrawnAsATable(width: CGFloat) async throws {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    let s = Sections(store: store)
    let page = NotePage(sections: s, target: .workspace("research/supplier-calls.csv")).environment(s)
    let rep = try #require(await Offscreen.draw(page, size: NSSize(width: width, height: 900), settle: 1))
    if let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] { try Offscreen.write(rep, "\(dir)/workspace-csv-\(Int(width)).png") }
    let w = min(width, 780) - 64
    let card = Offscreen.ink(rep, in: CGRect(x: 32, y: 100, width: w, height: 70))
    let table = Offscreen.ink(rep, in: CGRect(x: 32, y: 190, width: w, height: 400))
    #expect(card > 0.01 && table > 0.01, "width \(width): card \(card), table \(table)")
  }
}
