import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// The iPhone app's own logic: what a link opened from outside does, and the launch options the captures use.
@MainActor @Suite struct PhoneTests {
  @Test func aPairingLinkAsksFirst() {
    let m = PhoneModel()
    m.handle(URL(string: "suslik://pair?server=https%3A%2F%2Fexample.com&code=ABCD2345")!)
    #expect(m.pendingPair?.server == "https://example.com")
    #expect(m.pendingPair?.code == "ABCD2345")
    // Nothing is signed in by the link itself.
    #expect(m.signingIn == false)
  }

  @Test func theLandingLinkToo() {
    let m = PhoneModel()
    m.handle(URL(string: "https://example.com/pair?code=ABCD2345")!)
    #expect(m.pendingPair?.host == "example.com")
  }

  /// suslik://settings/<page> from a chat card (feature: deeplinks): the page the iPhone has, at the connection's row.
  @Test func settingsLinksOpenTheirPage() {
    #expect(SettingsRequest(page: "ext-google-drive").settingsPage == .connections)
    #expect(SettingsRequest(page: "ext-google-drive").connection == "google-drive")
    #expect(SettingsRequest(page: "connections-telegram").connection == "telegram")
    #expect(SettingsRequest(page: "connections").connection == nil)
    #expect(SettingsRequest(page: "Updates").settingsPage == .updates)
    #expect(SettingsRequest(page: "devices").settingsPage == .devices)
    // Secrets (feature: settings.secrets): its list, a page, a key's Set sheet on API Keys.
    #expect(SettingsRequest(page: "secrets").settingsPage == .secrets)
    #expect(SettingsRequest(page: "secrets").secretsPage == nil)
    #expect(SettingsRequest(page: "secure").settingsPage == .secrets)
    #expect(SettingsRequest(page: "secrets-payments").secretsPage == .payments)
    #expect(SettingsRequest(page: "secrets-key-OPENAI_API_KEY").settingsPage == .secrets)
    #expect(SettingsRequest(page: "secrets-key-OPENAI_API_KEY").secretsPage == .keys)
    #expect(SettingsRequest(page: "secrets-key-OPENAI_API_KEY").secretKey == "OPENAI_API_KEY")
    #expect(SettingsRequest(page: "secrets-payments").secretKey == nil)
    #expect(SettingsRequest(page: nil).settingsPage == nil)
  }

  /// The Settings pages the Mac has, by the names the server's links and Find use (suslik://settings/<page>).
  // feature: auth.passkeys, auth.pair.show_code, settings.notifications, settings.appearance, settings.storage, settings.diagnostics, settings.telegram_mirror
  @Test func everySettingsPageHasItsLink() {
    #expect(SettingsRequest(page: "passkeys").settingsPage == .passkeys)
    #expect(SettingsRequest(page: "devices").settingsPage == .devices, "Connect a Device is on Devices")
    #expect(SettingsRequest(page: "notifications").settingsPage == .notifications)
    #expect(SettingsRequest(page: "appearance").settingsPage == .appearance)
    #expect(SettingsRequest(page: "themes").settingsPage == .appearance)
    #expect(SettingsRequest(page: "storage").settingsPage == .storage)
    #expect(SettingsRequest(page: "diagnostics").settingsPage == .diagnostics)
    #expect(SettingsRequest(page: "advanced").settingsPage == .diagnostics)
    #expect(SettingsRequest(page: "telegram-mirror").settingsPage == .chats)
    #expect(SettingsRequest(page: "read-aloud").settingsPage == nil, "not on the iPhone: Settings itself")
  }

  /// A vault note link from a reply opens the note viewer (feature: notes), not Quick Look.
  @Test func aNoteLinkOpensTheViewer() async throws {
    let m = PhoneModel()
    m.openDemo()
    m.handle(URL(string: "suslik://note/Projects/Notes%20on%20item%202.md")!)
    #expect(m.noteRequest?.target == .vault("Projects/Notes on item 2.md"))
    #expect(m.opening == nil)
    m.handle(URL(string: "suslik://settings/updates")!)
    #expect(m.settingsRequest?.settingsPage == .updates)
    m.handle(URL(string: "suslik://settings/secrets-key-OPENAI_API_KEY")!)
    #expect(m.settingsRequest?.secretKey == "OPENAI_API_KEY", "the key's name as it is written")
  }

  /// suslik://person/<id> (a reply, the Inbox's birthday) opens their page in People (feature: people.person).
  @Test func aPersonLinkOpensTheirPage() {
    let m = PhoneModel()
    m.openDemo()
    m.handle(URL(string: "suslik://person/p_marcus")!)
    #expect(m.personRequest == PersonRoute(id: "p_marcus"))
    // People and Graphs are real places now: the menu has no "Soon" left, and the captures open them.
    #expect(PhonePlace(rawValue: "people") == .people && PhonePlace(rawValue: "graphs") == .graphs)
  }

  @Test func otherLinksAreIgnored() {
    let m = PhoneModel()
    m.handle(URL(string: "https://example.com/somewhere")!)
    #expect(m.pendingPair == nil)
  }

  /// A workspace file tapped in a reply (feature: notes, deeplinks): downloaded through the gateway into the cache and
  /// shown in Quick Look (a CSV as its table), never handed to the system.
  @Test func aWorkspaceFileLinkOpensItsPreview() async throws {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    var system: [URL] = []
    let kept = Platform.openInSystem
    Platform.openInSystem = { system.append($0) }
    defer { Platform.openInSystem = kept }
    Platform.open(URL(string: "suslik://workspace/research/supplier-calls.csv")!)
    for _ in 0..<100 where m.preview == nil { try await Task.sleep(for: .milliseconds(20)) }
    let file = try #require(m.preview)
    #expect(file.lastPathComponent == "supplier-calls.csv")
    #expect(try String(contentsOf: file, encoding: .utf8).hasPrefix("date,supplier"))
    #expect(system.isEmpty && m.openProblem == nil)
    // A chat link opens the chat; a gone file says so.
    Platform.open(URL(string: "suslik://chat/101")!)
    #expect(m.chatRequest == 101)
    m.preview = nil
    m.handle(URL(string: "suslik://workspace/research/supplier-intros-2030-05-07.md")!)
    for _ in 0..<100 where m.openProblem == nil { try await Task.sleep(for: .milliseconds(20)) }
    #expect(m.openProblem?.contains("no longer") == true && m.preview == nil)
  }

  /// An id from the server is an id, whatever it starts with: the file is downloaded, into a cache of the test's own.
  @Test func aReceivedIdIsNotAFileOnThisPhone() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("file cache \(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let marker = root.appendingPathComponent("marker.txt")
    try Data("marker".utf8).write(to: marker)
    let files = ComposerFiles(caches: root.appendingPathComponent("caches", isDirectory: true))
    let a = try JSONDecoder().decode(SuslikKit.Attachment.self, from: JSONSerialization.data(withJSONObject: ["fileId": "local:" + marker.path, "name": "marker.txt"]))
    let opened = try await FileCache(files: files).url(fileId: a.fileId, name: a.name, backend: DemoBackend(wordDelay: 0))
    #expect(opened.path != marker.path && opened.path.hasPrefix(files.downloads.path + "/"))
    #expect(try Data(contentsOf: marker) == Data("marker".utf8))
  }

  /// A file of a message still waiting to be sent is read where it is.
  @Test func aWaitingFileOpensWhereItIs() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("file cache \(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let file = root.appendingPathComponent("waiting.txt")
    try Data("waiting".utf8).write(to: file)
    let files = ComposerFiles(caches: root.appendingPathComponent("caches", isDirectory: true))
    let opened = try await FileCache(files: files).url(for: SuslikKit.Attachment.local(path: file.path), backend: DemoBackend(wordDelay: 0))
    #expect(opened.path == file.path && !FileManager.default.fileExists(atPath: files.downloads.path))
  }

  @Test func theProcessStartIsBeforeNow() {
    let start = LaunchTiming.processStart
    #expect(start <= Date())
    #expect(Date().timeIntervalSince(start) < 600)
  }
}
