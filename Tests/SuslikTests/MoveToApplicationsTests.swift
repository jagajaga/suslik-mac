import Foundation
import Testing
@testable import Suslik

/// Moving the app into Applications on its first launch from elsewhere (MoveToApplications).
struct MoveToApplicationsTests {
  let apps = [URL(fileURLWithPath: "/Applications"), URL(fileURLWithPath: "/Users/someone/Applications")]

  @Test func offersOnlyForAnAppOutsideApplicationsNotAskedBeforeAndNotAutomated() {
    let downloads = URL(fileURLWithPath: "/Users/someone/Downloads/Suslik.app")
    #expect(MoveToApplications.shouldOffer(bundle: downloads, folders: apps, asked: false, automated: false))
    #expect(MoveToApplications.shouldOffer(bundle: URL(fileURLWithPath: "/Volumes/Suslik/Suslik.app"), folders: apps, asked: false, automated: false))
    #expect(!MoveToApplications.shouldOffer(bundle: downloads, folders: apps, asked: true, automated: false))
    #expect(!MoveToApplications.shouldOffer(bundle: downloads, folders: apps, asked: false, automated: true))
    #expect(!MoveToApplications.shouldOffer(bundle: URL(fileURLWithPath: "/Applications/Suslik.app"), folders: apps, asked: false, automated: false))
    #expect(!MoveToApplications.shouldOffer(bundle: URL(fileURLWithPath: "/Applications/Tools/Suslik.app"), folders: apps, asked: false, automated: false))
    #expect(!MoveToApplications.shouldOffer(bundle: URL(fileURLWithPath: "/Users/someone/Applications/Suslik.app"), folders: apps, asked: false, automated: false))
    // `swift run`: a bare binary, no bundle to move.
    #expect(!MoveToApplications.shouldOffer(bundle: URL(fileURLWithPath: "/tmp/build/debug"), folders: apps, asked: false, automated: false))
    // A folder whose name only starts like Applications is not it.
    #expect(MoveToApplications.shouldOffer(bundle: URL(fileURLWithPath: "/Applications Old/Suslik.app"), folders: apps, asked: false, automated: false))
  }

  @Test func anAppNotTranslocatedIsItsOwnOriginal() {
    let u = URL(fileURLWithPath: "/Users/someone/Downloads/Suslik.app")
    #expect(MoveToApplications.originalURL(of: u) == u)
  }

  @Test func installMovesTheAppAndReplacesTheCopyThere() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("move-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let downloads = root.appendingPathComponent("Downloads"), folder = root.appendingPathComponent("Applications")
    let app = downloads.appendingPathComponent("Suslik.app")
    try fm.createDirectory(at: app.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try Data("new".utf8).write(to: app.appendingPathComponent("Contents/version"))
    let old = folder.appendingPathComponent("Suslik.app")
    try fm.createDirectory(at: old.appendingPathComponent("Contents"), withIntermediateDirectories: true)
    try Data("old".utf8).write(to: old.appendingPathComponent("Contents/version"))

    let dest = try MoveToApplications.install(app, into: folder)

    #expect(dest.standardizedFileURL.path == old.standardizedFileURL.path)
    #expect(try String(contentsOf: dest.appendingPathComponent("Contents/version"), encoding: .utf8) == "new")
    #expect(!fm.fileExists(atPath: app.path))
  }

  @Test func installMakesTheFolderWhenThereIsNone() throws {
    let fm = FileManager.default
    let root = fm.temporaryDirectory.appendingPathComponent("move-\(UUID().uuidString)")
    defer { try? fm.removeItem(at: root) }
    let app = root.appendingPathComponent("Suslik.app")
    try fm.createDirectory(at: app, withIntermediateDirectories: true)
    let dest = try MoveToApplications.install(app, into: root.appendingPathComponent("Home/Applications"))
    #expect(fm.fileExists(atPath: dest.path))
  }
}
