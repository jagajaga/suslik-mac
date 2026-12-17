import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Suslik
import SuslikUI

/// Links open the right chat: what asks the main window to open something from outside it
/// goes through ShowRequests, never a direct `.suslikShow` post or a fixed delay, and the window's foot has one notice.
/// feature: deeplinks
@Suite struct OpenRightChatGuardTests {
  static let root = SelectionSummaryGuardTests.sources.deletingLastPathComponent().deletingLastPathComponent()

  static func text(_ path: String) throws -> String { try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8) }

  /// The body of `func [name](` in [text] (the first one), braces counted.
  static func body(of name: String, in text: String) -> String? {
    guard let start = text.range(of: "func \(name)(") else { return nil }
    var depth = 0, opened = false
    var i = start.upperBound
    while i < text.endIndex {
      let c = text[i]
      if c == "{" { depth += 1; opened = true }
      if c == "}" { depth -= 1; if opened && depth == 0 { return String(text[start.lowerBound...i]) } }
      i = text.index(after: i)
    }
    return nil
  }

  /// The callers that open something from outside the window, or from a click whose answer comes later.
  static let callers: [(file: String, funcs: [String])] = [
    ("Sources/Suslik/SystemServices.swift", ["route"]),
    ("Sources/Suslik/SearchPalette.swift", ["route"]),
    ("Sources/Suslik/SuslikApp.swift", ["post"]),
    ("Sources/Suslik/Notifier.swift", ["click", "chat", "inbox"]),
    ("Sources/Suslik/QuickAsk.swift", ["open", "show"]),
    ("Sources/Suslik/Sections/SectionsModel.swift", ["open", "reply", "act"]),
  ]

  @Test func theCallersGoThroughShowRequests() throws {
    for (file, funcs) in Self.callers {
      let text = try Self.text(file)
      for f in funcs {
        let body = try #require(Self.body(of: f, in: text), "\(file): no func \(f)")
        #expect(!body.contains(".suslikShow"), "\(file) \(f) posts .suslikShow itself: ask ShowRequests")
        #expect(!body.contains("asyncAfter"), "\(file) \(f) waits a fixed time: ShowRequests holds a request until a window takes it")
      }
    }
    // The menu bar's and Quick Ask's: the last `show` and `open` in QuickAsk.swift are theirs.
    let quick = try Self.text("Sources/Suslik/QuickAsk.swift")
    #expect(!quick.contains("post(name: .suslikShow"))
  }

  /// Every `.suslikShow` post, by file: a request from outside the window goes through ShowRequests (the one post
  /// there); the rest are plain posts made in the window (its links, its menus, the screenshot runs). A new post fails
  /// here until it is listed as one or the other.
  @Test func everyShowPostIsListed() throws {
    let request = ["Sources/Suslik/ShowRequests.swift": 1]
    let inWindow = [
      "Sources/Suslik/ChatListCaptures.swift": 1,  // the chat list's screenshot runs
      "Sources/Suslik/ChatList/ChatListController.swift": 1,  // Continue in New Chat (N2: not in this change)
      "Sources/Suslik/ChatActionsUI.swift": 1,  // Tidy Chats Now (its menu items)
      "Sources/Suslik/ChatList/ScrollBench.swift": 1,
      "Sources/Suslik/ChatView.swift": 5,  // with the meeting bar's source chats (ChatContextBar, shared)
      "Sources/Suslik/FilesView.swift": 2,
      "Sources/Suslik/Sections/GraphsModel.swift": 1,
      "Sources/Suslik/Sections/GraphsView.swift": 1,
      "Sources/Suslik/Sections/MapView.swift": 1,
      "Sources/Suslik/Sections/MeetingsView.swift": 5,  // Open Their Page on a speaker row, a speaker tapped in the transcript
      "Sources/Suslik/Sections/NamingAdapters.swift": 2,  // the progress sheet's and Voices to Name's Open
      "Sources/Suslik/Sections/NotesView.swift": 4,
      "Sources/Suslik/Sections/PeopleView.swift": 5,  // with the voice section's recordings (PersonVoice, shared)
      // follow, suslikLinks, chatAbout (N2) and showChat without a click (Discuss in a Chat).
      "Sources/Suslik/Sections/SectionsModel.swift": 4,
      "Sources/Suslik/SidebarView.swift": 1,
      "Sources/Suslik/Support.swift": 66,  // the screenshot runs (with Contours' screens, --captures contours; Circles and Asks' held answer, --captures circles; Connected Susliks and Asked by Me, --captures peers)
      "Sources/Suslik/SuslikApp.swift": 11,  // the Go menu and Chat About Chats
    ]
    var found: [String: Int] = [:]
    let sources = Self.root.appendingPathComponent("Sources").resolvingSymlinksInPath()
    let e = FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)
    for case let url as URL in e?.allObjects ?? [] where url.pathExtension == "swift" {
      let n = try String(contentsOf: url, encoding: .utf8).components(separatedBy: "post(name: .suslikShow,").count - 1
      let relative = url.resolvingSymlinksInPath().pathComponents.dropFirst(sources.pathComponents.count)
      if n > 0 { found[(["Sources"] + relative).joined(separator: "/")] = n }
    }
    let listed = request.merging(inWindow) { $0 + $1 }
    let differ = Set(found.keys).union(listed.keys).filter { found[$0] != listed[$0] }.sorted().map { "\($0): \(found[$0] ?? 0) found, \(listed[$0] ?? 0) listed" }
    #expect(differ.isEmpty, "list each .suslikShow post as a request (ShowRequests) or a plain post in the window:\n\(differ.joined(separator: "\n"))")
  }

  /// One notice at the window's foot: FootNotice is the one capsule there, RefusalNotice and the open notice are both
  /// it, and RootView shows them through one slot.
  @Test func oneNoticeCapsule() throws {
    let ui = try Self.text("Sources/SuslikUI/FreshnessIndicator.swift")
    #expect(ui.components(separatedBy: "in: Capsule())").count - 1 == 1, "a second capsule beside FootNotice's")
    let start = try #require(ui.range(of: "public struct RefusalNotice"))
    let refusal = try #require(ui[start.lowerBound...].range(of: "\n}\n").map { String(ui[start.lowerBound..<$0.upperBound]) })
    #expect(refusal.contains("FootNotice(") && !refusal.contains("Capsule"))
    let root = try Self.text("Sources/Suslik/RootView.swift")
    #expect(root.contains("NoticeSlot(") && !root.contains("RefusalNotice(") && !root.contains("FootNotice("))
    let slot = try Self.text("Sources/Suslik/ShowRequests.swift")
    #expect(slot.contains("FootNotice(") && slot.contains("RefusalNotice(store: store)") && !slot.contains("Capsule"))
    // The late answer's notice grows to the message field's width and wraps the name to two lines (OpenNoticeLayoutTests).
    #expect(slot.contains("lines: 2, maxWidth: ChatView.composerWidth"), "the open notice cuts the chat's name sooner than it must")
  }
}

/// The notice never cuts a chat's name while there is room: as wide as the place gives it, the name whole on one line;
/// narrower, it wraps to a second line before it is cut. Measured as AppKit lays it out, at the widths of a 1600 and a
/// 900 point window's message field. feature: deeplinks
@MainActor @Suite struct OpenNoticeLayoutTests {
  static func height(_ text: String, width: CGFloat) -> CGFloat {
    let notice = FootNotice(symbol: "bubble.left", tint: .accentColor, text: text, lines: 2, maxWidth: ChatView.composerWidth, button: "Open", close: {})
    let host = NSHostingView(rootView: notice.frame(width: width))
    host.layoutSubtreeIfNeeded()
    return host.fittingSize.height
  }

  @Test func theNameWrapsBeforeItIsCut() {
    let short = "Trip to Golvik is ready"
    let long = "Supplier shortlist for the harbour office, the spring fair and the new workshop is ready"
    let one = Self.height(short, width: 1100)
    #expect(Self.height(long, width: 1100) == one, "a name that fits the message field's width was wrapped")
    let two = Self.height(long, width: 500)
    #expect(two > one * 1.5, "the name was cut to one line with room for two (\(one) vs \(two))")
    // Three lines' worth: still two lines, the rest cut.
    #expect(Self.height(long + " " + long + " " + long, width: 500) == two)
  }
}
