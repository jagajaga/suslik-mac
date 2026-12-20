import AppKit
import SwiftUI
import UserNotifications
import SuslikKit
import SuslikUI

// feature: notify.push
/// Native notifications: finished bot replies (for chats not on screen, or any chat while the app is in the
/// background) and the bot's inbox items. A reply notification shows the chat's picture, answers with Reply, takes
/// Mark as Read, and goes away when the chat is read here or on another device. Clicking opens the chat at the first
/// reply it announced.
@MainActor
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
  static let shared = Notifier()
  static let replyCategory = "suslik.reply"
  /// Where clicks and replies go (the signed-in store, set by AppModel).
  var store: Store?
  /// What a click opens goes through it (feature: deeplinks).
  private let requests: ShowRequests
  /// Starts what a click does with the server (tests hold it).
  private let run: (@escaping @MainActor () async -> Void) -> Void
  /// Hands a notification to the system (tests keep them).
  var deliver: @MainActor (UNNotificationRequest) async -> Void = { try? await UNUserNotificationCenter.current().add($0) }
  /// A notification's picture (tests hold it).
  var pictureFor: @MainActor (Chat, Backend) async -> UNNotificationAttachment? = { await Notifier.picture(for: $0, backend: $1) }
  /// Tests: replies and Inbox items announced (to `deliver`), though the tests are no app.
  var on = false
  /// The system's answer about notifications (Settings shows it; diagnostics report it).
  private(set) var authorization: UNAuthorizationStatus = .notDetermined
  private(set) var alertsOn = false
  /// Per chat: the first reply its current notifications announced (a click opens the chat there).
  private var firstUnread: [Int64: Int64] = [:]
  /// Inbox categories made so far (one per set of actions), registered with the reply category.
  private(set) var inboxCategories: [String: UNNotificationCategory] = [:]

  // No banners for the demo, whether `--demo` or the sign-in's "Try the Demo" (feature: auth.sign_in).
  private var enabled: Bool { Bundle.main.bundleIdentifier != nil && !LaunchOptions.current.demo && !AppRun.demo }
  /// Whether replies and Inbox items are announced (tests: to `deliver` only, never the system's centre).
  private var announces: Bool { enabled || on }

  init(requests: ShowRequests = .shared, run: @escaping (@escaping @MainActor () async -> Void) -> Void = { work in Task { await work() } }) {
    self.requests = requests
    self.run = run
  }

  /// Clicks reach the app from its launch on, also one that started it (set before anything else can stop the launch).
  func becomeDelegate() {
    guard enabled else { return }
    UNUserNotificationCenter.current().delegate = self
  }

  func requestPermission() {
    guard enabled else { return }
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    registerCategories()
    center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
      Task { @MainActor in await Notifier.shared.refreshStatus() }
    }
  }

  func refreshStatus() async {
    guard enabled else { return }
    let s = await UNUserNotificationCenter.current().notificationSettings()
    authorization = s.authorizationStatus
    alertsOn = s.alertSetting == .enabled || s.notificationCenterSetting == .enabled
  }

  private func registerCategories() {
    let reply = UNTextInputNotificationAction(identifier: "reply", title: String(localized: "Reply"), options: [],
                                              textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Message"))
    let read = UNNotificationAction(identifier: "read", title: String(localized: "Mark as Read"), options: [])
    let chat = UNNotificationCategory(identifier: Notifier.replyCategory, actions: [reply, read], intentIdentifiers: [],
                                      hiddenPreviewsBodyPlaceholder: String(localized: "New reply"), options: [])
    UNUserNotificationCenter.current().setNotificationCategories(Set([chat] + inboxCategories.values))
  }

  // MARK: replies

  /// [store]: the account the reply is in; its sign-in goes with the notification (a click acts only in it).
  func botReplied(chat: Chat, message: Message, shown: Bool, in store: Store) {
    if shown && NSApp.isActive {
      // In the chat on screen: no banner, only (if he wants it) a soft sound.
      if Prefs.shared.soundsInOpenChat, !chat.muted { NSSound(named: "Tink")?.play() }
      return
    }
    guard announces, !chat.muted else { return }
    let first = firstUnread[chat.id] ?? message.id
    firstUnread[chat.id] = first
    let content = Notifier.content(chat: chat, message: message, preview: Prefs.shared.notificationPreview)
    content.userInfo["firstMessageId"] = first
    let signIn = store.session.signInId
    content.userInfo["signIn"] = signIn
    let backend = store.backend
    Task {
      if let a = await pictureFor(chat, backend) { content.attachments = [a] }
      // Signed out, or into another account, while the picture loaded: not this account's to say any more.
      guard self.store?.session.signInId == signIn else { return }
      await deliver(UNNotificationRequest(identifier: "msg-\(chat.id)-\(message.id)", content: content, trigger: nil))
    }
  }

  static func content(chat: Chat, message: Message, preview: Bool) -> UNMutableNotificationContent {
    let c = UNMutableNotificationContent()
    c.title = chat.displayTitle
    let text = Markdown.preview(message.text, limit: 180)
    let body = text.isEmpty ? (message.card.map { "🗳 " + $0.title } ?? message.attachments.first.map { "📎 " + $0.name } ?? "") : text
    c.body = preview ? body : String(localized: "New reply")
    c.sound = .default
    c.threadIdentifier = "chat-\(chat.id)"
    c.categoryIdentifier = replyCategory
    c.userInfo = ["chatId": chat.id, "messageId": message.id]
    return c
  }

  /// The chat was read (here, from a notification, or on another device): its notifications go.
  func chatRead(_ chatId: Int64) {
    firstUnread[chatId] = nil
    guard enabled else { return }
    let center = UNUserNotificationCenter.current()
    Task {
      let ids = await center.deliveredNotifications().filter { $0.request.content.threadIdentifier == "chat-\(chatId)" }.map(\.request.identifier)
      if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
    }
  }

  func signedOut() {
    firstUnread = [:]
    guard enabled else { return }
    UNUserNotificationCenter.current().removeAllDeliveredNotifications()
    UNUserNotificationCenter.current().removeAllPendingNotificationRequests()
  }

  /// The chat's picture as a notification attachment: its image once downloaded, else its emoji on its colour.
  static func picture(for chat: Chat, backend: Backend) async -> UNNotificationAttachment? {
    let dir = AppIdentity.current.temporary("suslik-notify")
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dest = dir.appendingPathComponent("\(chat.id)-\(chat.avatar.version)-\(UUID().uuidString.prefix(6)).png")
    var png: Data?
    if let id = chat.avatar.fileId,
       let u = try? await FileCache.shared.url(fileId: id, name: "avatar-v\(chat.avatar.version)", backend: backend) {
      png = try? Data(contentsOf: u)
    }
    if png == nil {
      let r = ImageRenderer(content: EmojiBadge(avatar: chat.avatar, title: chat.displayTitle).frame(width: 128, height: 128))
      r.scale = 2
      if let cg = r.cgImage { png = NSBitmapImageRep(cgImage: cg).representation(using: .png, properties: [:]) }
    }
    guard let png, (try? png.write(to: dest)) != nil else { return nil }
    return try? UNNotificationAttachment(identifier: "picture", url: dest, options: nil)
  }

  // MARK: the bot's inbox

  /// A new inbox item (the live "inbox" event) of [store]'s: a notification with its own buttons.
  func inboxArrived(_ id: String, in store: Store) {
    guard announces else { return }
    let backend = store.backend, signIn = store.session.signInId
    Task {
      guard let item = try? await backend.inboxItem(id), !item.read, self.store?.session.signInId == signIn else { return }
      let c = UNMutableNotificationContent()
      c.title = item.title
      c.body = Markdown.preview(item.body, limit: 240)
      c.sound = .default
      c.threadIdentifier = "inbox"
      if item.priority == "high" { c.interruptionLevel = .timeSensitive }
      c.categoryIdentifier = inboxCategory(item)
      c.userInfo = ["inboxId": item.id, "signIn": signIn]
      await deliver(UNNotificationRequest(identifier: "inbox-\(item.id)", content: c, trigger: nil))
    }
  }

  /// The notice's buttons: the item's own, Reply where he can write back (InboxItem.takesReply), Mark as Read.
  func inboxCategory(_ item: InboxItem) -> String {
    let actions = item.actions
    let key = "suslik.inbox." + (item.takesReply ? "" : "asks.") + actions.map(\.id).joined(separator: ",")
    let id = key + "|" + actions.map(\.label).joined(separator: ",")
    if inboxCategories[id] == nil {
      let reply = UNTextInputNotificationAction(identifier: "reply", title: String(localized: "Reply"), options: [],
                                                textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Message"))
      let own = actions.map { UNNotificationAction(identifier: "action:" + $0.id, title: $0.label, options: []) }
      let read = UNNotificationAction(identifier: "read", title: String(localized: "Mark as Read"), options: [])
      inboxCategories[id] = UNNotificationCategory(identifier: id, actions: own + (item.takesReply ? [reply] : []) + [read], intentIdentifiers: [], options: [])
      if enabled { registerCategories() }
    }
    return id
  }

  // MARK: clicks and buttons

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions { [.banner, .sound, .list] }

  // feature: notify.actions
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let info = Clicked(response.notification.request.content.userInfo)
    let action = response.actionIdentifier
    let typed = (response as? UNTextInputNotificationResponse)?.userText
    await MainActor.run { Notifier.shared.click(info: info, action: action, typed: typed) }
  }

  /// What a notification carries, read for its click.
  struct Clicked: Sendable {
    var chatId: Int64?
    var messageId: Int64?
    var first: Int64?
    var inboxId: String?
    /// The sign-in it was made in (`Session.signInId`); nil in one from before this was kept.
    var signIn: String?

    init(_ info: [AnyHashable: Any]) {
      chatId = (info["chatId"] as? NSNumber)?.int64Value
      messageId = (info["messageId"] as? NSNumber)?.int64Value
      first = (info["firstMessageId"] as? NSNumber)?.int64Value
      inboxId = info["inboxId"] as? String
      signIn = info["signIn"] as? String
    }
  }

  /// A click on a notification, or one of its buttons. Only in the sign-in it was made in: another account's (or an
  /// unknown one's) opens the window and nothing else; nothing is sent, read or done, and a reply typed into it comes
  /// back as "Reply not sent" with its text, as on Android.
  func click(info: Clicked, action: String, typed: String?) {
    if action == UNNotificationDismissActionIdentifier { return }
    guard let store, let signIn = info.signIn, signIn == store.session.signInId else {
      if action == "reply" { if let typed, !Self.blank(typed) { replyNotSent(typed) } }
      else if action == UNNotificationDefaultActionIdentifier { requests.showWindowOnly() }
      return
    }
    if let id = info.inboxId { inbox(id, action: action, typed: typed, in: store) }
    else if let chatId = info.chatId { chat(chatId, action: action, typed: typed, messageId: info.messageId, first: info.first, in: store) }
  }

  private static func blank(_ s: String) -> Bool { s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

  /// What he typed into another account's notification, given back to him.
  private func replyNotSent(_ typed: String) {
    let c = UNMutableNotificationContent()
    c.title = String(localized: "Reply not sent")
    c.body = typed
    c.sound = .default
    run { [deliver] in await deliver(UNNotificationRequest(identifier: "not-sent-\(UUID().uuidString)", content: c, trigger: nil)) }
  }

  private func chat(_ chatId: Int64, action: String, typed: String?, messageId: Int64?, first: Int64?, in store: Store) {
    switch action {
    case "reply":
      if let typed, !Self.blank(typed) {
        store.send(chatId: chatId, text: typed, replyTo: messageId.map { ReplyTo(messageId: $0) })
      }
    case "read":
      Task { await store.markRead(chatId: chatId, upTo: messageId) }
    default:
      requests.ask(DeepLink.chat(id: chatId, message: first ?? messageId).showTarget, from: store)
    }
  }

  private func inbox(_ id: String, action: String, typed: String?, in store: Store) {
    let backend = store.backend
    switch action {
    case "reply":
      if let typed, !Self.blank(typed) { run { _ = try? await backend.inboxReply(id, text: typed) } }
    case "read": run { try? await backend.inboxRead(id) }
    case let a where a.hasPrefix("action:"): run { _ = try? await backend.inboxAction(id, action: String(a.dropFirst(7))) }
    default:
      // Its place in the order is the click's, taken before the server is asked: by its answer he may have gone on.
      guard let click = requests.click(from: store) else { return }
      run { [requests] in
        switch try? await backend.inboxOpen(id) {
        case .chat(let c):
          requests.answer(click, DeepLink.chat(id: c, message: nil).showTarget, title: store.chat(c)?.displayTitle ?? "")
        case .target(let s):
          requests.answer(click, link: s, title: Sections.linkTitle(s, ""), target: DeepLinks.inAppTarget(s)) { DeepLinks.open(s, requests: requests) }
        case nil:
          requests.answer(click, DeepLink.inbox(id: id).showTarget, title: String(localized: "Inbox"))
        }
      }
    }
  }
}

/// A chat's emoji (or initials) on its colour, for notification pictures.
private struct EmojiBadge: View {
  let avatar: Avatar
  let title: String
  var body: some View {
    ZStack {
      Circle().fill(Color(hex: avatar.color) ?? .gray)
      if !avatar.emoji.isEmpty { Text(avatar.emoji).font(.system(size: 64)) }
      else {
        Text(title.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased())
          .font(.system(size: 48, weight: .semibold)).foregroundStyle(.white)
      }
    }
  }
}
