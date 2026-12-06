import AppKit
import SwiftUI
import Testing
import UserNotifications
@testable import Suslik
@testable import SuslikKit

// feature: deeplinks
// What the tests of "links open the right chat" (OpenRightChatTests) run on: invented accounts (acorn, birch) with
// chats 101-104, whose server answers the test holds, and one app's worth of what opens chats, each part the test's
// own (its notification centre, its clock, the window it brings forward, the notifications it delivers).

/// Calls the test holds: each waits where it is until the test releases it.
@MainActor final class Held<T: Sendable> {
  private(set) var entered = 0
  private var held: [CheckedContinuation<T, Error>] = []

  func pass() async throws -> T {
    entered += 1
    return try await withCheckedThrowingContinuation { held.append($0) }
  }

  func release(_ r: Result<T, Error>) { if !held.isEmpty { held.removeFirst().resume(with: r) } }
}

/// An account's server: its chats, the answers to Inbox clicks held by the test, and what was asked of it.
final class AccountFixture: Backend, @unchecked Sendable {
  let name: String
  let server: String
  private let lock = NSLock()
  private var _paths: [String] = []
  private let _chats: [Chat]
  var paths: [String] { lock.withLock { _paths } }
  let opens: Held<InboxOpen>
  let replies: Held<Message>

  @MainActor init(_ name: String, server: String) {
    self.name = name
    self.server = server
    opens = Held()
    replies = Held()
    _chats = [101, 102, 103, 104].enumerated().map { i, id in Chat(id: id, title: "Plan \(id)", updatedAt: 1_800_000_000 - Double(i)) }
  }

  static func acorn() -> AccountFixture { MainActor.assumeIsolated { AccountFixture("acorn", server: "https://a.example") } }
  static func birch() -> AccountFixture { MainActor.assumeIsolated { AccountFixture("birch", server: "https://b.example") } }

  var session: Session { Session(server: server, token: "\(name)-token", ownerName: "Owner", botName: "Bot") }

  private func note(_ s: String) { lock.withLock { _paths.append(s) } }
  func no() throws -> Never { throw GatewayError(status: 404, message: "Not here") }

  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    note("\(method) \(path)")
    if path.hasPrefix("api/v1/inbox/"), path.hasSuffix("/open") {
      switch try await opens.pass() {
      case .chat(let id): return try JSONSerialization.data(withJSONObject: ["chatId": id])
      case .target(let t): return try JSONSerialization.data(withJSONObject: ["target": t])
      }
    }
    if path.hasPrefix("api/v1/inbox/"), path.hasSuffix("/reply") { return try JSONEncoder().encode(try await replies.pass()) }
    if path.hasPrefix("api/v1/inbox/"), path.hasSuffix("/read") || path.hasSuffix("/action") { return Data("{}".utf8) }
    if path == "api/v1/inbox" { return Data(#"{"items":[]}"#.utf8) }
    if path.hasPrefix("api/v1/inbox/") {
      return try JSONSerialization.data(withJSONObject: ["id": "i1", "title": "A question", "body": "Which day?", "kind": "info", "priority": "normal",
                                                         "actions": [], "createdAt": 1_800_000_000, "read": false])
    }
    try no()
  }
  func login(username: String, password: String, totp: String, deviceName: String) async throws -> Session { try no() }
  func logout() async throws {}
  func chats() async throws -> [Chat] { _chats }
  func folders() async throws -> FolderView { FolderView(folders: []) }
  func createFolder(title: String, emoji: String, chatIds: [Int64]) async throws -> Folder { try no() }
  func updateFolder(id: Int64, title: String?, emoji: String?) async throws -> Folder { try no() }
  func deleteFolder(id: Int64) async throws { try no() }
  func reorderFolders(ids: [Int64]) async throws -> FolderView { try no() }
  func addChat(_ chatId: Int64, toFolder folderId: Int64) async throws -> Folder { try no() }
  func removeChat(_ chatId: Int64, fromFolder folderId: Int64) async throws -> Folder { try no() }
  func decideSuggestion(id: Int64, accept: Bool) async throws -> FolderView { try no() }
  func messages(chatId: Int64, before: Int64?, limit: Int) async throws -> (messages: [Message], hasMore: Bool) {
    note("messages \(chatId)")
    return ([Message(id: chatId * 10, chatId: chatId, role: "assistant", text: "Hello from \(chatId)", date: 1_800_000_000)], false)
  }
  func messages(chatId: Int64, after: Int64, limit: Int) async throws -> (messages: [Message], hasMore: Bool) { ([], false) }
  func send(chatId: Int64, clientId: String, text: String, fileIds: [String], replyTo: ReplyTo?, prompt: String?) async throws -> Message {
    note("send \(chatId)")
    return Message(id: chatId * 10 + Int64(paths.count), chatId: chatId, role: "user", text: text, date: 1_800_000_002, clientId: clientId)
  }
  func createChat(title: String?) async throws -> Chat { note("new chat"); return Chat(id: 105, title: "Plan 105", updatedAt: 1_800_000_100) }
  func updateChat(chatId: Int64, patch: ChatPatch) async throws -> Chat { try no() }
  func deleteChat(chatId: Int64) async throws { try no() }
  func search(query: String, chatId: Int64?, limit: Int) async throws -> [Message] { [] }
  func deleteMessages(chatId: Int64, ids: [Int64]) async throws -> [Int64] { try no() }
  func markRead(chatId: Int64, messageId: Int64) async throws { note("read \(chatId)") }
  func upload(fileURL: URL, mimeType: String) async throws -> SuslikKit.Attachment { try no() }
  func fileData(fileId: String) async throws -> Data { try no() }
  func answerCard(chatId: Int64, cardId: String, clientId: String, reply: CardReply, card: Card) async throws -> (card: Card, message: Message) { try no() }
  func setFavourite(chatId: Int64, messageId: Int64, on: Bool) async throws -> Message { try no() }
  func favourites(limit: Int) async throws -> [Favourite] { [] }
  func files(kind: FileKind, query: String, chatId: Int64?, before: String?, limit: Int) async throws -> (files: [FileItem], next: String?) { ([], nil) }
  func mergeChats(_ chatIds: [Int64], clientKey: String) async throws -> Chat { try no() }
  func dossier(pid: String) async throws -> PersonDossier { try no() }
  func meeting(id: String) async throws -> MeetingDetail { try no() }
  nonisolated func events() -> AsyncThrowingStream<LiveEvent, Error> { AsyncThrowingStream { _ in } }
}

/// A main window as on his screen, on a Mac without one (CI): not shrunk to a screen that is not there, key when the
/// test says so, and named as the scene names its main windows.
final class DeskWindow: NSWindow {
  var key = true
  override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
  override var isKeyWindow: Bool { key && isVisible }
}

/// One app's worth of what opens chats, each part a test's own.
@MainActor final class Desk {
  let center = NotificationCenter()
  /// What bringing the main window forward finds; nil: none, one is being opened.
  var front: NSWindow?
  private(set) var broughtForward = 0
  /// The requests' clock: the test moves it.
  var clock: Duration = .seconds(1000)
  private(set) var shown: [(target: String, window: NSWindow?)] = []
  private(set) var requests: ShowRequests!
  private(set) var notifier: Notifier!
  /// Set: a click's work waits in `work` for the test.
  var holdsWork = false
  private(set) var work: [@MainActor () async -> Void] = []
  /// Clicks whose work is done.
  private(set) var finished = 0
  /// The notifications handed to the system.
  private(set) var delivered: [UNNotificationRequest] = []
  /// Set: a notification's picture waits for the test.
  var pictures: Held<Int>?
  private(set) var windows: [NSWindow] = []

  init() {
    requests = ShowRequests(center: center, showWindow: { [unowned self] in
      broughtForward += 1
      return front
    }, now: { [unowned self] in clock })
    requests.onShow = { [unowned self] in shown.append(($0, $1)) }
    notifier = Notifier(requests: requests, run: { [unowned self] w in
      let whole: @MainActor () async -> Void = { [weak self] in await w(); self?.finished += 1 }
      if holdsWork { work.append(whole) } else { Task { await whole() } }
    })
    notifier.on = true
    notifier.deliver = { [unowned self] in delivered.append($0) }
    notifier.pictureFor = { [unowned self] _, _ in
      if let pictures { _ = try? await pictures.pass() }
      return nil
    }
  }

  var targets: [String] { shown.map(\.target) }

  func runWork() {
    let all = work
    work = []
    for w in all { Task { await w() } }
  }

  /// A click on a reply's notification of [store]'s account (nil: one that says no account).
  func clickChat(_ id: Int64, of store: Store?, action: String = UNNotificationDefaultActionIdentifier, typed: String? = nil) {
    var info: [AnyHashable: Any] = ["chatId": NSNumber(value: id), "messageId": NSNumber(value: id * 10)]
    if let store { info["signIn"] = store.session.signInId }
    notifier.click(info: Notifier.Clicked(info), action: action, typed: typed)
  }

  /// A click on an Inbox notification of [store]'s account.
  func clickInbox(_ id: String = "i1", of store: Store?, action: String = UNNotificationDefaultActionIdentifier, typed: String? = nil) {
    var info: [AnyHashable: Any] = ["inboxId": id]
    if let store { info["signIn"] = store.session.signInId }
    notifier.click(info: Notifier.Clicked(info), action: action, typed: typed)
  }

  /// A main window showing [view], as the scene shows it.
  func window(_ view: some View, size: NSSize = NSSize(width: 1180, height: 780)) -> (window: DeskWindow, host: NSView) {
    _ = NSApplication.shared
    let w = DeskWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable, .miniaturizable, .closable, .fullSizeContentView],
                       backing: .buffered, defer: false)
    w.identifier = NSUserInterfaceItemIdentifier("main-test")
    w.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view)
    host.sizingOptions = []
    let content = NSView(frame: NSRect(origin: .zero, size: size))
    w.contentView = content
    host.frame = content.bounds
    host.autoresizingMask = [.width, .height]
    content.addSubview(host)
    w.makeKeyAndOrderFront(nil)
    windows.append(w)
    return (w, host)
  }

  func root(_ store: Store) -> (window: DeskWindow, host: NSView) { window(RootView(store: store, requests: requests, signOut: {})) }

  func closeAll() { for w in windows where w.isVisible { w.close() } }

  static func store(_ b: AccountFixture) -> Store { Store(session: b.session, backend: b, outbox: Outbox(url: nil)) }

  /// A model whose sign-ins and pairings reach [accounts] by server.
  func model(_ accounts: [AccountFixture]) -> AppModel {
    let m = AppModel(testing: (), requests: requests, notifier: notifier)
    m.pairer = { link, _ in Session(server: link.server, token: "paired", ownerName: "Owner", botName: "Bot") }
    m.backendFor = { s in accounts.first { $0.server == s.server }! }
    return m
  }

  /// A key press in [w], as AppKit hands it on.
  func type(_ s: String, in w: NSWindow) {
    let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber,
                             context: nil, characters: s, charactersIgnoringModifiers: s, isARepeat: false, keyCode: 7)!
    NSApp.sendEvent(e)
  }
}

func pairLink(_ b: AccountFixture) -> PairLink {
  PairLink(string: "suslik://pair?server=\(b.server.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)&code=K7M2QX9P")!
}
