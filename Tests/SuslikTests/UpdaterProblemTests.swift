import Foundation
import Sparkle
import Testing
@testable import Suslik

/// What the Mac's updater says when it cannot install (feature: updates): a background check that fails is shown by
/// Sparkle to no one, so its error is kept in plain words; a copy that cannot replace itself says why.
@MainActor @Suite struct UpdaterProblemTests {
  static func sparkle(_ code: SUError, _ info: [String: Any] = [:]) -> NSError {
    NSError(domain: SUSparkleErrorDomain, code: Int(code.rawValue), userInfo: info)
  }

  @Test func noUpdateAndCancellingAreNoProblem() {
    #expect(FeedSource.problem(nil) == nil)
    #expect(FeedSource.problem(Self.sparkle(.noUpdateError)) == nil)
    #expect(FeedSource.problem(Self.sparkle(.installationCanceledError)) == nil)
    #expect(FeedSource.problem(Self.sparkle(.installationAuthorizeLaterError)) == nil)
  }

  @Test func aNewerVersionThisMacCannotRunIsSaid() {
    let e = Self.sparkle(.noUpdateError, [SPUNoUpdateFoundReasonKey: NSNumber(value: SPUNoUpdateFoundReason.systemIsTooOld.rawValue)])
    #expect(FeedSource.problem(e) == "The newest version needs a newer version of macOS than this Mac has.")
  }

  @Test func aFailedInstallIsKeptInItsOwnWords() {
    let e = Self.sparkle(.signatureError, [NSLocalizedDescriptionKey: "The update is improperly signed."])
    #expect(FeedSource.problem(e) == "The last update didn't install: The update is improperly signed.")
  }

  @Test func aCopyThatCannotReplaceItselfSaysWhy() throws {
    #expect(Updates.locationProblem(bundlePath: "/private/var/folders/x/AppTranslocation/ABC/d/Suslik.app")?.hasPrefix("Suslik is running from a copy macOS made") == true)
    #expect(Updates.locationProblem(bundlePath: "/Volumes/Suslik/Suslik.app") == "Suslik is running from the disk image. Drag it to Applications and open it from there.")
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("upd-\(UUID().uuidString)")
    let app = dir.appendingPathComponent("Suslik.app")
    try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path); try? FileManager.default.removeItem(at: dir) }
    #expect(Updates.locationProblem(bundlePath: app.path) == nil, "its own folder, writable: it can update itself")
    try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: dir.path)
    #expect(Updates.locationProblem(bundlePath: app.path)?.contains("administrator's password") == true)
  }
}
