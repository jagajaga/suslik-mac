import AppKit
import Foundation
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// A change or an action waiting for the server that is not saved on this Mac says so on its own line.
@MainActor @Suite(.serialized) struct MemoryUnsavedLooksTests {
  /// Gmail's sheet with both actions and a priority waiting in [cache], as drawn, and where its words were laid out in
  /// it. `SUSLIK_SNAPSHOTS=DIR` saves it as [name].
  static func draw(_ cache: MemorySourceCache, name: String, width: CGFloat,
                   look: NSAppearance.Name) async throws -> (rep: NSBitmapImageRep, frames: [String: CGRect]) {
    let d = DemoBackend(wordDelay: 0)
    cache.show(try #require(try await d.memorySources()), offline: true)
    cache.enqueue(MemorySourcePending(source: "gmail", change: .priority(.high)))
    cache.enqueue(try #require(MemorySourcePending(source: "gmail", action: .feedNow)))
    cache.enqueue(try #require(MemorySourcePending(source: "gmail", action: .backupNow)))
    let probe = ContrastProbe()
    let sheet = MemorySourceSheet(editor: MemorySourceEditor(source: try #require(cache.list?["gmail"]), backend: d, cache: cache),
                                  maxHeight: .infinity, width: width, follows: false) {}
    // Only measures the height: it has no probe, so only the drawn sheet's words are in it.
    let host = NSHostingView(rootView: sheet)
    host.frame = NSRect(x: 0, y: 0, width: width, height: 2400)
    host.layoutSubtreeIfNeeded()
    let rep = try #require(await Offscreen.draw(sheet.environment(\.contrastProbe, probe),
                                                size: NSSize(width: width, height: ceil(host.fittingSize.height)), look: look, settle: 0.5))
    // Copied here: the probe forgets a piece when its view goes.
    let frames = probe.frames
    // Checked first: without its frame, the test cannot say why the lines are missing.
    let status = try #require(frames["source status"], "\(name): source status was not laid out: \(frames.keys.sorted())")
    #expect(Offscreen.ink(rep, in: status) > 0, "\(name): source status is blank: \(frames.keys.sorted())")
    if let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] {
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      try Offscreen.write(rep, "\(dir)/memory-source-gmail-\(name).png")
    }
    return (rep, frames)
  }

  /// The priority's line, and each action's badge and its [line], have frames with ink in them; its [other] line has no
  /// frame. Ink does not prove the words. The names are written out, so a sheet with nothing in it cannot pass.
  static func check(_ drawn: (rep: NSBitmapImageRep, frames: [String: CGRect]), line: String, not other: String, _ name: String) {
    let keys = drawn.frames.keys.sorted()
    for piece in ["source priority detail", "action feed-now", "action feed-now \(line)", "action backup-now", "action backup-now \(line)"] {
      let frame = drawn.frames[piece]
      #expect(frame != nil, "\(name): \(piece) was not laid out: \(keys)")
      #expect(frame.map { Offscreen.ink(drawn.rep, in: $0) > 0 } == true, "\(name): \(piece) is missing or blank: \(keys)")
    }
    for piece in ["action feed-now \(other)", "action backup-now \(other)"] {
      #expect(drawn.frames[piece] == nil, "\(name): \(piece) is there: \(keys)")
    }
  }

  @Test(arguments: [560, 440] as [CGFloat]) func anActionThatIsNotSavedSaysSo(width: CGFloat) async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("memory-unsaved-look-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    // A file where the queue's folder goes: no save works.
    let blocked = root.appendingPathComponent("queue")
    try Data("x".utf8).write(to: blocked)
    for look in [NSAppearance.Name.aqua, .darkAqua] {
      let shown = "\(Int(width))-\(look == .aqua ? "light" : "dark")"
      let unsaved = MemorySourceCache(url: blocked.appendingPathComponent("sources.json"), account: "a1")
      let p = try await Self.draw(unsaved, name: "unsaved-\(shown)", width: width, look: look)
      Self.check(p, line: "unsaved", not: "text", "unsaved-\(shown)")
      // Saved: the line it has always had.
      let saved = MemorySourceCache(url: root.appendingPathComponent("saved-\(look.rawValue)/sources.json"), account: "a1")
      let q = try await Self.draw(saved, name: "saved-\(shown)", width: width, look: look)
      Self.check(q, line: "text", not: "unsaved", "saved-\(shown)")
    }
  }

  /// A setting's line has one probe whatever it says, so its words are checked in the source, as are the action's.
  @Test func bothLinesSayIt() throws {
    let file = try #require(SelectionSummaryGuardTests.swiftFiles().first { $0.lastPathComponent == "MemorySourceSheet.swift" })
    let sheet = try String(contentsOf: file, encoding: .utf8)
    #expect(sheet.contains("editor.isUnsaved(k, account: account) ? Self.unsaved : editor.isPending(k, account: account) ? Self.waiting : editor.unconfirmed(k, account: account) ?? otherwise"), "a setting's line")
    #expect(sheet.contains("detail(.backupAccount, nil, account: $0)"), "an account’s own line")
    #expect(sheet.contains("Text(Self.unsaved)"), "an action's line")
    #expect(sheet.contains(#"String(localized: "Waiting. May be lost if Suslik quits.")"#))
  }
}
