import Foundation
import Testing
@testable import SuslikKit

/// Suslik Exp (the experimental channel's app, docs/EXPERIMENTAL.md) runs beside Suslik on one Mac, signed in to
/// another server: nothing either keeps may be the other's. AppIdentity names everything the app keeps outside its
/// own defaults; the guard below fails when code names a folder, a Keychain item or a temporary folder itself.
@Suite struct AppIdentityTests {
  let suslik = AppIdentity(exp: false), exp = AppIdentity(exp: true)

  @Test func theBundleIdSaysWhichApp() {
    #expect(AppIdentity(bundleID: "me.jagajaga.suslik.mac.exp").exp)
    #expect(AppIdentity(bundleID: "me.jagajaga.suslik.ios.exp").exp)
    #expect(!AppIdentity(bundleID: "me.jagajaga.suslik.mac").exp)
    #expect(!AppIdentity(bundleID: "me.jagajaga.suslik.ios").exp)
    #expect(!AppIdentity(bundleID: nil).exp)
    // The tests (and `swift run`) are Suslik: its names stay what they always were.
    #expect(AppIdentity.current == suslik)
    #expect(SessionStore.service == "me.jagajaga.suslik.mac")
    #expect(LocalSetupStore.defaultService == "me.jagajaga.suslik.mac.setup")
  }

  @Test func suslikKeepsItsNames() {
    #expect(suslik.name == "Suslik")
    #expect(suslik.keychainService("me.jagajaga.suslik.mac") == "me.jagajaga.suslik.mac")
    #expect(suslik.supportDirectory.lastPathComponent == "Suslik")
    #expect(suslik.cachesDirectory.lastPathComponent == "Suslik")
    #expect(suslik.vmHomeName == ".suslik")
    #expect(suslik.linkScheme == "suslik")
    #expect(suslik.temporary("suslik-notify").lastPathComponent == "suslik-notify")
  }

  @Test func suslikExpSharesNothingWithSuslik() {
    #expect(exp.name == "Suslik Exp")
    for base in ["me.jagajaga.suslik.mac", "me.jagajaga.suslik.mac.setup"] {
      #expect(exp.keychainService(base) != suslik.keychainService(base))
    }
    #expect(exp.supportDirectory != suslik.supportDirectory)
    #expect(exp.cachesDirectory != suslik.cachesDirectory)
    // Neither folder is inside the other's (a cache clear of one must not reach the other).
    #expect(!exp.supportDirectory.path.hasPrefix(suslik.supportDirectory.path + "/"))
    #expect(!exp.cachesDirectory.path.hasPrefix(suslik.cachesDirectory.path + "/"))
    #expect(exp.vmHomeName != suslik.vmHomeName)
    #expect(exp.vmHomeName.count <= ".suslik-e2e".count)  // the VM's socket paths stay as short as the e2e check's
    #expect(exp.temporary("suslik-notify") != suslik.temporary("suslik-notify"))
    #expect(exp.linkScheme == "suslik-exp")
  }

  @Test func linksFromOutsideAreReadAsTheAppsOwn() {
    let chat = URL(string: "suslik-exp://chat/101?suggestion=s1")!
    #expect(exp.isOwnLink(chat))
    #expect(exp.internalLink(chat).absoluteString == "suslik://chat/101?suggestion=s1")
    #expect(exp.isOwnLink(URL(string: "SUSLIK://chat/1")!))   // the server's links, inside the app
    // Suslik does not take Suslik Exp's links, and changes nothing it is given.
    #expect(!suslik.isOwnLink(chat))
    #expect(suslik.internalLink(chat) == chat)
    #expect(exp.internalLink(URL(string: "https://example.com/x")!).absoluteString == "https://example.com/x")
    // A pairing link opened in Suslik Exp pairs it.
    let pair = PairLink(string: "suslik-exp://pair?server=https%3A%2F%2Fexp.example.com&code=K7M2QX9P")
    #expect(pair?.server == "https://exp.example.com")
  }

  // MARK: the guard

  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

  static func lines(_ dir: String) -> [(String, Int, String)] {
    let e = FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)
    return (e?.allObjects as? [URL] ?? []).filter { $0.pathExtension == "swift" && $0.lastPathComponent != "AppIdentity.swift" }
      .flatMap { f in
        ((try? String(contentsOf: f, encoding: .utf8)) ?? "").components(separatedBy: "\n").enumerated()
          .filter { !$0.element.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
          .map { (f.path.replacingOccurrences(of: root.path + "/", with: ""), $0.offset + 1, $0.element) }
      }
  }

  /// The apps' code (the Mac's, the shared code, the iPhone's; not the end-to-end check, which keeps its own) never
  /// names where it keeps things: Application Support, Caches, a Keychain service of the app's, a fixed temporary
  /// folder. AppIdentity does, so Suslik Exp's are its own.
  @Test func nothingIsKeptUnderANameOfItsOwn() {
    let code = ["Sources/Suslik", "Sources/SuslikKit", "Sources/SuslikUI", "iOS/App"].flatMap(Self.lines)
    #expect(code.count > 10_000, "sources not found")
    // A folder's fixed name (no interpolation, no extension: "Suslik-voice", not "chat-export-\(UUID())" or a file).
    let fixedTemp = try! Regex(#"temporaryDirectory\.appendingPathComponent\("[^"\\.]*"(, isDirectory: true)?\)"#)
    var hits: [String] = []
    for (file, n, l) in code {
      let named = l.contains("for: .applicationSupportDirectory") || l.contains("for: .cachesDirectory")
        || (l.contains("\"me.jagajaga.suslik.") && l.range(of: "keychainService(") == nil && !l.contains("Logger(subsystem:")
            && !l.contains("PasteboardType("))
        // A fixed folder in the Mac's temporary directory, which every app of the user's shares (the iPhone's is the app's).
        || (!file.hasPrefix("iOS/") && l.contains(fixedTemp))
      if named { hits.append("\(file):\(n): \(l.trimmingCharacters(in: .whitespaces))") }
    }
    #expect(hits.isEmpty, "Keep it under AppIdentity.current's names (Suslik Exp must not share it):\n\(hits.joined(separator: "\n"))")
  }
}
