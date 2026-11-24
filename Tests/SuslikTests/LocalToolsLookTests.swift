import AppKit
import Foundation
import SwiftUI
import Testing
import TGUIKit
@testable import Suslik
@testable import SuslikKit

/// Settings ▸ Tools and what the bot ran under its reply, drawn offscreen (the design notes):
/// `SUSLIK_SNAPSHOTS=DIR swift test --filter LocalToolsLookTests` writes the pictures (two widths, light and dark).
@MainActor @Suite(.serialized) struct LocalToolsLookTests {
  static let profiles = [
    Firefox.Profile(name: "default-release", path: "/Users/me/Library/Application Support/Firefox/Profiles/abcd.default-release", isDefault: true),
    Firefox.Profile(name: "Work", path: "/Users/me/Library/Application Support/Firefox/Profiles/efgh.work", isDefault: false),
  ]

  static let firefoxTools: [MCPTool] = [
    ("list_pages", "List the open tabs: title, URL and which one is selected."),
    ("new_page", "Open a new tab at a URL."),
    ("navigate_page", "Navigate the selected tab to a URL, or back and forward."),
    ("take_snapshot", "A text snapshot of the page with a uid for each element, to click and fill by uid."),
    ("click_by_uid", "Click the element with this uid from the latest snapshot."),
    ("fill_by_uid", "Type into the input with this uid."),
    ("screenshot_page", "A picture of the visible part of the page."),
    ("evaluate_script", "Run a JavaScript function in the page and return its result."),
  ].map { MCPTool(name: $0.0, description: $0.1) }

  /// Firefox (his own profile, Firefox open without remote control), a running server from Claude Desktop, and one
  /// that keeps crashing.
  static func host(firefoxRunning: Bool = true) -> LocalToolsHost {
    let h = LocalToolsHost(folder: nil)
    let ff = FakeFirefoxForPictures(running: firefoxRunning)
    h.firefoxControl = ff
    h.firefoxApp = { "/Applications/Firefox.app" }
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func log(_ lines: [String]) -> [LocalToolsHost.LogLine] { lines.enumerated().map { .init(id: $0.offset, at: now.addingTimeInterval(Double($0.offset)), text: $0.element) } }
    var firefox = LocalToolsHost.Runtime()
    firefox.status = .running
    firefox.tools = firefoxTools
    firefox.log = log(["Starting", "$ npx -y @mozilla/firefox-mcp@latest --tool-preset basic --connect-existing --marionette-port 2828",
                       "Firefox MCP server running on stdio", "Running · 8 tools"])
    var files = LocalToolsHost.Runtime()
    files.status = .running
    files.tools = [MCPTool(name: "read_file", description: "Read a file"), MCPTool(name: "list_directory", description: "List a folder")]
    var notes = LocalToolsHost.Runtime()
    notes.status = .crashed("exited with code 1", retryAt: Date().addingTimeInterval(8))
    notes.crashes = 3
    h.preview(servers: [
      LocalServerConfig(id: "firefox", name: "Firefox", firefox: FirefoxSettings(profilePath: profiles[0].path, profileName: "default-release", marionettePort: 1)),
      LocalServerConfig(id: "filesystem", name: "filesystem", command: "npx", args: ["-y", "@modelcontextprotocol/server-filesystem", "/Users/me/Desktop"]),
      LocalServerConfig(id: "notes", name: "Obsidian notes", command: "uvx", args: ["mcp-obsidian"], enabled: false),
    ], runtime: ["firefox": firefox, "filesystem": files, "notes": notes],
    paths: ToolPaths(path: "/opt/homebrew/bin", node: "/opt/homebrew/bin/node", npx: "/opt/homebrew/bin/npx", nodeVersion: "v22.11.0"),
    firefox: firefoxRunning ? .needsReopen : .closed)
    return h
  }

  static let looks: [(NSAppearance.Name, String)] = [(.aqua, "light"), (.darkAqua, "dark")]
  static var dir: String? { ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] }

  @Test(arguments: [640, 960] as [CGFloat]) func thePaneDrawsItsSwitchServersAndTheSelectedServer(width: CGFloat) async throws {
    LocalToolsSettings.profiles = { Self.profiles }
    if let dir = Self.dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    for (look, name) in Self.looks {
      for (sel, firefoxRunning) in [("firefox", true), ("firefox", false), ("filesystem", true)] {
        let h = Self.host(firefoxRunning: firefoxRunning)
        let view = LocalToolsSettings(host: h, callLog: nil, selection: sel).formStyle(.grouped)
        let rep = try #require(await Offscreen.draw(view, size: NSSize(width: width, height: sel == "firefox" ? 1500 : 1100), look: look, settle: 0.8))
        // The switch and its words, then the three servers.
        #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 20, width: width - 60, height: 60)) > 0.01, "\(width) \(name): the switch")
        #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 150, width: width - 60, height: 150)) > 0.01, "\(width) \(name): the servers")
        try Offscreen.write(rep, "\(Self.dir ?? NSTemporaryDirectory())/tools-\(sel)\(firefoxRunning ? "" : "-closed")-\(Int(width))-\(name).png")
      }
      let off = Self.host()
      off.preview(servers: off.servers, runtime: off.runtime, paths: off.paths, firefox: .needsReopen, off: true)
      try Offscreen.write(await Offscreen.draw(LocalToolsSettings(host: off, callLog: nil, selection: "firefox").formStyle(.grouped),
                                               size: NSSize(width: width, height: 700), look: look, settle: 0.8),
                          "\(Self.dir ?? NSTemporaryDirectory())/tools-off-\(Int(width))-\(name).png")
      let empty = LocalToolsHost(folder: nil)
      empty.preview(servers: [], runtime: [:], paths: ToolPaths(path: "", node: nil, npx: nil, nodeVersion: nil), firefox: .closed)
      try Offscreen.write(await Offscreen.draw(LocalToolsSettings(host: empty, callLog: nil).formStyle(.grouped),
                                               size: NSSize(width: width, height: 420), look: look, settle: 0.8),
                          "\(Self.dir ?? NSTemporaryDirectory())/tools-empty-no-node-\(Int(width))-\(name).png")
    }
  }

  @Test func theSheetsDraw() async throws {
    guard let dir = Self.dir else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    for (look, name) in Self.looks {
      try Offscreen.write(await Offscreen.draw(AddFirefoxSheet(profiles: Self.profiles, add: { _ in }, cancel: {}), size: NSSize(width: 480, height: 330), look: look),
                          "\(dir)/sheet-add-firefox-\(name).png")
      try Offscreen.write(await Offscreen.draw(EditServerSheet(original: nil, save: { _ in }, cancel: {}), size: NSSize(width: 520, height: 520), look: look),
                          "\(dir)/sheet-add-server-\(name).png")
      let edit = LocalServerConfig(id: "filesystem", name: "filesystem", command: "npx", args: ["-y", "@modelcontextprotocol/server-filesystem", "/Users/me/Desktop"], env: ["DEBUG": "1"])
      try Offscreen.write(await Offscreen.draw(EditServerSheet(original: edit, save: { _ in }, cancel: {}), size: NSSize(width: 520, height: 520), look: look),
                          "\(dir)/sheet-edit-server-\(name).png")
    }
  }

  // MARK: under the reply

  static let runs = [
    LocalToolRun(server: "Firefox", tool: "navigate_page", summary: "example.com — Navigated to https://example.com/", ok: true, ms: 1240),
    LocalToolRun(server: "Firefox", tool: "take_snapshot", summary: "Example Domain · heading \"Example Domain\", 1 link", ok: true, ms: 380),
    LocalToolRun(server: "Firefox", tool: "click_by_uid", summary: "No element with uid 12 in the latest snapshot", ok: false, ms: 95),
  ]

  static func message(_ runs: [LocalToolRun], id: Int64 = 20_000) -> Message {
    var m = Message(id: id, chatId: ChatListTests.chat.id, role: "assistant", text: "The page's title is **Example Domain**.", date: 1_800_100_000 + Double(id))
    m.localTools = runs
    return m
  }

  /// The lines are in the message column under the reply, whole (the parts are as tall as they want), at every width.
  @Test(arguments: [567, 900, 1400] as [CGFloat]) func whatRanIsWholeUnderTheReply(width: CGFloat) async throws {
    for (look, name) in Self.looks {
      for (label, runs) in [("three", Self.runs), ("many", Self.runs + Self.runs)] {
        let h = ChatListTests.Harness(width: width, height: 700)
        h.window.appearance = NSAppearance(named: look)
        await h.show(ChatListTests.messages(4) + [Self.message(runs)], request: ScrollRequest(message: nil, animated: false))
        await CardLayoutTests.draw(h)
        let (index, it) = try CardLayoutTests.row(h, 20_000)
        let v = try #require(h.list.table.viewNecessary(at: index) as? MessageRowView, "\(width): the row is drawn")
        let parts = try #require(v.bottomFrameForTesting, "\(width): parts under the text")
        let wants = try #require(v.bottomFittingHeight)
        #expect(wants <= parts.height + 0.5, "\(width) \(label): the parts want \(wants), have \(parts.height)")
        let zone = it.geometry.zone
        #expect(parts.minX >= zone.minX - 0.5 && parts.maxX <= zone.maxX + 0.5, "\(width) \(label): in the message column")
        #expect(parts.height >= CGFloat(min(runs.count, 3)) * 16, "\(width) \(label): a line per call (\(parts.height))")
        if let dir = Self.dir { try CardLayoutTests.render(h, to: "\(dir)/chat-\(label)-\(Int(width))-\(name).png") }
      }
    }
  }

  @Test func durationsReadShort() {
    #expect(LocalToolRunLine.duration(95) == "95 ms")
    #expect(LocalToolRunLine.duration(1240) == "1.2 s")
    #expect(LocalToolRunLine.duration(125_000) == "2 min 5 s")
  }
}

/// What ran on the Mac has one look: only LocalToolsLines draws a message's localTools.
@Suite struct LocalToolsComponentGuardTests {
  @Test func onlyLocalToolsLinesDrawsWhatRan() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Sources/Suslik")
    let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)!.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    var drawers: [String] = []
    for f in files where f.lastPathComponent != "LocalToolsLines.swift" {
      let s = try String(contentsOf: f, encoding: .utf8)
      if s.contains("LocalToolRunLine(") || s.contains(".localTools.map") || s.contains("ForEach(m.localTools") || s.contains("run.summary") { drawers.append(f.lastPathComponent) }
    }
    #expect(drawers.isEmpty, "draw localTools with LocalToolsLines: \(drawers)")
  }
}

final class FakeFirefoxForPictures: FirefoxControl, @unchecked Sendable {
  let running: Bool
  init(running: Bool) { self.running = running }
  func isRunning() async -> Bool { running }
  func open(app: String, arguments: [String]) async throws {}
  func quit(timeout: Double) async -> Bool { true }
}
