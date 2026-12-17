import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// Settings ▸ Backups' key sheet keeps the key to the screen in front of the owner: its window is left out of screen
/// capture and sharing, its text cannot be selected, a copy stays on this device and is cleared, and on the iPhone it is
/// blanked while captured and hidden after a screenshot. Then the page and the sheet drawn against the demo server
/// (`SUSLIK_SNAPSHOTS=DIR swift test --filter BackupsGuardTests` writes the pictures). feature: settings.backups
@MainActor @Suite struct BackupsGuardTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static func source(_ rel: String) throws -> String { try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) }
  static let page = "Sources/SuslikUI/BackupsSettings.swift"

  static func shownFlow(_ demo: DemoBackend) async -> KeySheetFlow {
    await demo.demoBackups(.keyNotConfirmed)
    let f = KeySheetFlow(spec: .backup, secrets: SecretsModel(backend: demo, signer: DemoSigner(), pollEvery: 0.01, pollFor: 5),
                         demoSetUpCode: DemoSecrets.code, pick: { _ in [2, 5, 8] })
    await f.start()
    return f
  }

  /// The window that shows the key sheet is left out of screenshots, recordings and sharing; a window without it is not.
  @Test func theKeySheetsWindowIsLeftOutOfCapture() async throws {
    _ = NSApplication.shared
    let f = await Self.shownFlow(DemoBackend(wordDelay: 0))
    #expect(f.step == .showing)
    func window(_ v: some View) async -> NSWindow {
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 520, height: 420), styleMask: [.titled], backing: .buffered, defer: false)
      w.contentView = NSHostingView(rootView: v)
      w.contentView?.layoutSubtreeIfNeeded()
      try? await Task.sleep(nanoseconds: 300_000_000)
      return w
    }
    let sheet = await window(KeyPanel(flow: f))
    #expect(sheet.sharingType == .none)
    let page = await window(Text("Backups"))
    #expect(page.sharingType != .none, "only the key's window is left out")
  }

  @Test func theKeySheetIsGuardedInItsSource() throws {
    let s = try Self.source(Self.page)
    #expect(!s.contains("textSelection(.enabled)"), "the key is never selectable")
    #expect(s.contains("    sheet\n      .outOfCaptures { flow.screenshotTaken() }\n"), "the key sheet keeps itself out of captures")
    #expect(s.contains("#if os(macOS)\n    background(NoCaptureWindow())\n"), "which on the Mac leaves its window out")
    #expect(s.contains("@Environment(\\.isSceneCaptured)") && s.contains("captured || phase != .active"), "blank while captured, and in the app switcher")
    #expect(s.contains("ScreenshotNotice.name") && s.contains("flow.screenshotTaken()"), "hidden after a screenshot")
    #expect(s.contains("Hidden because a screenshot was taken"))
    for kept in ["@SceneStorage", "@AppStorage", "UserDefaults", "print(", "NSLog(", "Log."] {
      #expect(!s.contains(kept), "the key is never kept or logged: \(kept)")
    }
    // The key is drawn in one place only: the key sheet's grid.
    for f in SelectionSummaryGuardTests.swiftFiles() where f.lastPathComponent != "BackupsSettings.swift" {
      #expect(!(try String(contentsOf: f, encoding: .utf8)).contains("KeyGrid("), "\(f.lastPathComponent) draws a key itself")
    }
    let p = try Self.source("Sources/SuslikUI/Platform.swift")
    #expect(p.contains("pb.prepareForNewContents(with: .currentHostOnly)"), "the Mac's copy stays on this Mac")
    #expect(p.contains("if pb.changeCount == ours { pb.clearContents() }"), "cleared after a minute when still ours")
    #expect(p.contains("[.localOnly: true, .expirationDate: now.addingTimeInterval(clipboardSeconds)]"), "the iPhone's copy: local only, expiring")
    #expect(p.contains("UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: copyOptions())"))
    #expect(KeyGuard.clipboardSeconds == 60)
  }

  /// A copied key carries the concealed and transient markers, so clipboard managers neither show nor keep it.
  /// (What the pasteboard then holds is not checked here: a test run outside a screen session, as CI's, has none.)
  @Test func theCopyIsConcealedAndTransient() {
    let item = KeyGuard.item("Demo4Kq7NotRealX")
    #expect(Set(item.types) == [.string, KeyGuard.concealed, KeyGuard.transient])
    #expect(item.string(forType: .string) == "Demo4Kq7NotRealX")
    #expect(KeyGuard.concealed.rawValue == "org.nspasteboard.ConcealedType" && KeyGuard.transient.rawValue == "org.nspasteboard.TransientType")
  }

  /// Change where backups go is one form for the Mac and the iPhone, built from the shared sheet pieces, and its secret
  /// key is typed in a secure field, never kept or logged.
  @Test func theDestinationFormIsOneSharedForm() throws {
    let s = try Self.source("Sources/SuslikUI/BackupsDestination.swift")
    #expect(s.contains("SecretsSheet(") && s.contains("SecureField(\"Secret key\""), "the shared sheet; the secret in a secure field")
    #expect(s.contains(".onDisappear { flow.close()"), "the secret goes with the form")
    for own in SecretsGuardTests.shapes + ["@SceneStorage", "@AppStorage", "UserDefaults", "print(", "NSLog(", "Log.", "Platform.copy("] {
      #expect(!s.contains(own), "BackupsDestination.swift: \(own)")
    }
    // No other screen makes its own form or sends the change itself.
    for f in SelectionSummaryGuardTests.swiftFiles() where !["BackupsDestination.swift", "BackupsSettings.swift"].contains(f.lastPathComponent) {
      let t = try String(contentsOf: f, encoding: .utf8)
      #expect(!t.contains("BackupDestinationFlow(") && !t.contains("BackupStorage.change("), "\(f.lastPathComponent) builds its own destination form")
    }
    #expect(try Self.source(Self.page).contains("BackupDestinationPanel(backend:"), "the page opens the one form")
  }

  // MARK: pictures

  static let states: [DemoBackupState] = [.working, .keyNotConfirmed, .failed, .partial, .running, .tooSoon, .mirrorRefused, .mirrorLastFailed,
                                          .unknown, .noKey, .notSetUp, .oldServer, .onDisk, .commandLine, .commandLineNamed,
                                          .storageBox]

  @Test func pagesAndSheetDraw() async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    let demo = DemoBackend(wordDelay: 0)
    let looks: [(String, NSAppearance.Name)] = dir == nil ? [("light", .aqua)] : [("light", .aqua), ("dark", .darkAqua)]
    let widths: [CGFloat] = dir == nil ? [640] : [640, 1000, 1180, 1600]
    for state in dir == nil ? [.keyNotConfirmed] : Self.states {
      await demo.demoBackups(state)
      let m = BackupsModel(backend: demo)
      await m.load()
      for (look, name) in looks {
        for w in widths {
          let rep = try #require(await Offscreen.draw(BackupsSettings(model: m), size: NSSize(width: w, height: 940), look: name, settle: 0.5))
          #expect(Offscreen.ink(rep, in: CGRect(x: max(40, (w - 700) / 2 + 40), y: 30, width: 380, height: 20)) > 0.003, "\(state): the banner")
          if let dir { try Offscreen.write(rep, "\(dir)/backups-\(state.rawValue)-\(Int(w))-\(look).png") }
        }
      }
    }
    // Change where backups go: each storage filled in, checking, and refused (the demo's invented keys).
    for (look, name) in looks {
      for picture in BackupDestinationFlow.pictures {
        let d = DemoBackend(wordDelay: 0)
        await d.demoBackups(.working)
        await d.demoBackupCheck(seconds: picture == "checking" ? 120 : 0)
        let f = BackupDestinationFlow(first: false, changes: ConnectorChanges(secrets: SecretsModel(backend: d, signer: DemoSigner(), pollEvery: 0.05, pollFor: 300),
                                                                            demoSetUpCode: DemoSecrets.code))
        if f.fillForPicture(picture) {
          if picture == "checking" { Task { await f.send() } } else { await f.send() }
        }
        let rep = try #require(await Offscreen.draw(BackupDestinationPanel(flow: f).frame(maxHeight: .infinity, alignment: .top),
                                                    size: NSSize(width: 540, height: 600), look: name, settle: 0.8))
        if picture == "checking" { #expect(f.working, "still checking when drawn") }
        if picture == "error" { #expect(f.problem != nil) }
        if let dir { try Offscreen.write(rep, "\(dir)/destination-\(picture)-\(look).png") }
      }
    }
    // The key sheet: shown (the demo's invented key), copied, then asking for groups. A fresh flow for each picture:
    // a sheet that goes away drops its key (onDisappear), as it must.
    for (look, name) in looks {
      for step in ["shown", "copied", "confirm"] {
        let f = await Self.shownFlow(demo)
        if step == "copied" { f.copied = true }
        if step == "confirm" { f.saved() }
        let rep = try #require(await Offscreen.draw(KeyPanel(flow: f).frame(maxHeight: .infinity, alignment: .top), size: NSSize(width: 520, height: 400),
                                                    look: name, settle: 0.4))
        if step == "shown" { #expect(Offscreen.ink(rep, in: CGRect(x: 30, y: 100, width: 460, height: 90)) > 0.003, "the key's grid") }
        if let dir { try Offscreen.write(rep, "\(dir)/key-sheet-\(step)-\(look).png") }
      }
    }
  }
}
