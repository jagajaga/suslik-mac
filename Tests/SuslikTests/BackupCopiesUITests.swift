import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikUI
@testable import SuslikKit

/// The copies of his backup on screen (feature: settings.backups): a copy's part of its add-on's sheet in each step, the
/// Backups page's Copies, and the rules the sheet keeps in its source (Pause signed, the pasted address secure and
/// emptied, no paste field on the iPhone, the catch listening before the page opens). Drawn against the demo server;
/// `SUSLIK_SNAPSHOTS=DIR swift test --filter BackupCopiesUITests` writes the pictures (light and dark, 1180 and 1600).
@MainActor @Suite(.serialized) struct BackupCopiesUITests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  static func source(_ rel: String) throws -> String { try String(contentsOf: root.appendingPathComponent(rel), encoding: .utf8) }

  @Test func theSheetKeepsItsRules() throws {
    let addons = try Self.source("Sources/SuslikUI/ConnectionsAddons.swift")
    // A copy's Pause is the signed change; its Resume the unsigned one; never the add-on's own switch.
    let copyButtons = try #require(addons.components(separatedBy: "if let copy, let k = copy.copy {").dropFirst().first?.components(separatedBy: "} else if c.paused {").first)
    #expect(copyButtons.contains("Button(\"Pause…\") { Task { await copy.pause() } }") && copyButtons.contains("await copy.resume()"))
    #expect(!copyButtons.contains("switchOff") && !copyButtons.contains("ConnectorChanges.resume"))
    // The pasted address: a secure field, emptied before it is sent and with the sheet.
    #expect(addons.contains("SecureField(text: $pasted"))
    let send = try #require(addons.components(separatedBy: "private func sendPasted()").last)
    #expect(send.range(of: "pasted = \"\"")!.lowerBound < send.range(of: "setup.send(")!.lowerBound)
    #expect(addons.contains(".onDisappear { pasted = \"\"; pasting = false; browser.close() }"))
    #expect(addons.contains("setup.part(canPaste: Platform.canPasteSignIn)"))
    // The iPhone offers no paste field (its sign-in window has no address to copy).
    let platform = try Self.source("Sources/SuslikUI/Platform.swift")
    let can = try #require(platform.components(separatedBy: "public static var canPasteSignIn: Bool {").last?.components(separatedBy: "}").first)
    #expect(can.replacingOccurrences(of: " ", with: "").replacingOccurrences(of: "\n", with: "") == "#ifos(macOS)true#elsefalse#endif")
    // The catch listens before the server starts the sign-in, and the page opens after both.
    let setup = try Self.source("Sources/SuslikKit/BackupCopySetup.swift")
    let signIn = try #require(setup.components(separatedBy: "public func signIn(").last?.components(separatedBy: "public func send(").first)
    let listen = try #require(signIn.range(of: "try await catcher.start()")), start = try #require(signIn.range(of: "backend.startCopySignIn(id)"))
    let open = try #require(signIn.range(of: "open(page)"))
    #expect(listen.lowerBound < start.lowerBound && start.lowerBound < open.lowerBound)
    // Nothing of what passes through is logged or kept.
    for f in ["Sources/SuslikKit/BackupCopies.swift", "Sources/SuslikKit/BackupCopySetup.swift", "Sources/SuslikUI/ConnectionsAddons.swift"] {
      let s = try Self.source(f)
      for bad in ["print(", "NSLog(", "os_log(", "Logger(", "debugPrint(", "dump(", "UserDefaults", "@AppStorage", "@SceneStorage"] {
        #expect(!s.contains(bad), "\(f): \(bad)")
      }
    }
  }

  static func model(_ demo: DemoBackend) async -> ConnectionsModel {
    let m = ConnectionsModel(backend: demo, fast: 60, slow: 60)
    await m.load()
    return m
  }

  static func sheet(_ id: String, _ m: ConnectionsModel) -> some View {
    ConnectMoreSnapshotTests.top(MoreConnectorSheet(id: id, model: m, close: {}).environment(\.askSuslik) { _ in })
  }

  /// Each step draws its words: the sheet of a copy that is on, one waiting for its sign-in, one signing in (the Mac's
  /// paste offer), one ready to turn on; the Backups page's Copies.
  @Test func eachStepDraws() async throws {
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    if let dir { try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true) }
    let looks: [(String, NSAppearance.Name)] = dir == nil ? [("light", .aqua)] : [("light", .aqua), ("dark", .darkAqua)]
    for (look, name) in looks {
      let demo = DemoBackend(wordDelay: 0)
      await demo.demoBackups(.working)
      func sheet(_ file: String, _ id: String) async throws {
        let m = await Self.model(demo)
        let v = Self.sheet(id, m)
        let size = await ConnectMoreSnapshotTests.fitting(v, width: 480, look: name, settle: 0.8)
        let r = try #require(await Offscreen.draw(v, size: size, look: name, settle: 0.8))
        #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 16, width: 300, height: 24)) > 0.02, "\(file): its title")
        #expect(Offscreen.ink(r, in: CGRect(x: 20, y: 60, width: 440, height: 300)) > 0.01, "\(file): its words")
        if let dir { try Offscreen.write(r, "\(dir)/copy-\(file)-\(look).png") }
      }
      try await sheet("on", "my-copy-dropbox")
      try await sheet("needs-signin", "my-copy-drive")
      _ = try await demo.sectionsData("POST", "api/v1/connect/backup/copies/my-copy-drive/signin", query: [], body: JSONBody.data([:]))
      try await sheet("signing-in", "my-copy-drive")
      _ = try await demo.sectionsData("POST", "api/v1/connect/backup/copies/my-copy-drive/signin/input", query: [],
                                      body: JSONBody.data(["values": ["redirect": "http://localhost:53682/?state=demo-my-copy-drive&code=demo"]]))
      for _ in 0..<2 { _ = try await demo.sectionsData("GET", "api/v1/connect/backup/copies/my-copy-drive", query: [], body: nil) }
      try await sheet("ready", "my-copy-drive")

      let fresh = DemoBackend(wordDelay: 0)
      await fresh.demoBackups(.working)
      let m = await Self.model(fresh)
      let backups = BackupsModel(backend: fresh)
      await backups.load()
      for w in [1180, 1600] as [CGFloat] {
        let page = try #require(await Offscreen.draw(ConnectionsSettings(model: m), size: NSSize(width: w, height: 2600), look: name, settle: 1))
        if let dir { try Offscreen.write(page, "\(dir)/copies-addons-page-\(Int(w))-\(look).png") }
        let b = try #require(await Offscreen.draw(BackupsSettings(model: backups), size: NSSize(width: w, height: 1300), look: name, settle: 0.6))
        #expect(Offscreen.ink(b, in: CGRect(x: (w - 700) / 2 + 40, y: 420, width: 600, height: 300)) > 0.003, "the Copies section at \(w)")
        if let dir { try Offscreen.write(b, "\(dir)/copies-backups-page-\(Int(w))-\(look).png") }
      }
    }
  }
}
