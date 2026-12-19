import Foundation
import Testing
@testable import SuslikKit

/// The files that must stay shut while the device is locked are written with complete protection, all through
/// KeptFile.protection. Only a debug build's tests, with SUSLIK_TEST_HOST_LOCKED=1 (the test scripts on a Mac whose
/// screen session is locked), write them without, and a release build cannot.
@Suite struct KeptFileTests {
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
  /// Every source file that writes a completely protected file. A new one goes through the seam and is added here.
  static let writers = [
    "Circles/AuditKeys.swift", "Circles/CirclesLedger.swift", "Circles/CirclesModel.swift", "Circles/DigestMemory.swift",
    "Circles/Narrowings.swift", "Circles/OwnTexts.swift", "Circles/SignedAnswers.swift", "Circles/SignedQueue.swift",
    "ConnectBundled.swift", "GoogleSetup.swift",
  ]

  static func source(_ path: String) throws -> String {
    try String(contentsOf: root.appendingPathComponent("Sources/SuslikKit").appendingPathComponent(path), encoding: .utf8)
  }

  @Test func completeUnlessTheTestsOfALockedHostAskOtherwise() {
    let on = ["SUSLIK_TEST_HOST_LOCKED": "1"]
    #expect(KeptFile.protection([:], underTests: true) == .completeFileProtection)
    #expect(KeptFile.protection(["SUSLIK_TEST_HOST_LOCKED": "0"], underTests: true) == .completeFileProtection)
    #expect(KeptFile.protection(["SUSLIK_TEST_HOST_LOCKED": "yes"], underTests: true) == .completeFileProtection)
    #expect(KeptFile.protection(on, underTests: false) == .completeFileProtection, "the app itself never takes the opt-in")
    #expect(KeptFile.protection(on, underTests: true) == .noFileProtection)
    // what this process writes with: the tests do see XCTest loaded, so the opt-in works where it is set
    #expect(NSClassFromString("XCTestCase") != nil)
    let opted = ProcessInfo.processInfo.environment["SUSLIK_TEST_HOST_LOCKED"] == "1"
    #expect(KeptFile.protection == (opted ? .noFileProtection : .completeFileProtection))
  }

  /// The weaker answer exists in debug builds only: release builds compile it out.
  @Test func theWeakerAnswerIsCompiledOutOfReleaseBuilds() throws {
    let src = try Self.source("KeptFile.swift")
    let debug = try #require(src.range(of: "#if DEBUG")), end = try #require(src.range(of: "#endif", range: debug.upperBound..<src.endIndex))
    #expect(src[debug.upperBound..<end.lowerBound].contains("return .noFileProtection"))
    #expect(src.components(separatedBy: ".noFileProtection").count == 2, "no weaker answer outside #if DEBUG")
    #expect(src[end.upperBound...].contains("return .completeFileProtection"))
  }

  /// No source names complete protection or none but the seam, and every writer takes the seam's.
  @Test func everyProtectedWriteGoesThroughTheSeam() throws {
    let sources = Self.root.appendingPathComponent("Sources")
    let files = try #require(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
      .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
    #expect(files.count > 50)
    let named = /\.completeFileProtection(?!UntilFirstUserAuthentication|UnlessOpen)\b|\.noFileProtection\b|FileProtectionType|protectionKey/
    for f in files where f.lastPathComponent != "KeptFile.swift" {
      let text = try String(contentsOf: f, encoding: .utf8)
      let hits = text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        .filter { !$0.element.trimmingCharacters(in: .whitespaces).hasPrefix("//") && $0.element.contains(named) }
      #expect(hits.isEmpty, "\(f.path.replacingOccurrences(of: sources.path + "/", with: "")):\(hits.map { $0.offset + 1 }) names a protection: take KeptFile.protection")
    }
    for w in Self.writers {
      #expect(try Self.source(w).contains("options: [.atomic, KeptFile.protection]"), "\(w) writes without the seam's protection")
    }
  }
}
