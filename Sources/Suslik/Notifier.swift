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
  /// The system's answer about notifications (Settings shows it; diagnostics report it).
  private(set) var authorization: UNAuthorizationStatus = .notDetermined
  private(set) var alertsOn = false
  /// Per chat: the first reply its current notifications announced (a click opens the chat there).
  private var firstUnread: [Int64: Int64] = [:]
  /// Inbox categories made so far (one per set of actions), registered with the reply category.
  private var inboxCategories: [String: UNNotificationCategory] = [:]

  // No banners for the demo, whether `--demo` or the sign-in's "Try the Demo" (feature: auth.sign_in).
  private var enabled: Bool { Bundle.main.bundleIdentifier != nil && !LaunchOptions.current.demo && !AppRun.demo }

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

  func botReplied(chat: Chat, message: Message, shown: Bool) {
    if shown && NSApp.isActive {
      // In the chat on screen: no banner, only (if he wants it) a soft sound.
      if Prefs.shared.soundsInOpenChat, !chat.muted { NSSound(named: "Tink")?.play() }
      return
    }
    guard enabled, !chat.muted else { return }
    let first = firstUnread[chat.id] ?? message.id
    firstUnread[chat.id] = first
    let content = Notifier.content(chat: chat, message: message, preview: Prefs.shared.notificationPreview)
    content.userInfo["firstMessageId"] = first
    Task {
      if let a = await picture(for: chat) { content.attachments = [a] }
      try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "msg-\(chat.id)-\(message.id)", content: content, trigger: nil))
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
  private func picture(for chat: Chat) async -> UNNotificationAttachment? {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("suslik-notify", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let dest = dir.appendingPathComponent("\(chat.id)-\(chat.avatar.version)-\(UUID().uuidString.prefix(6)).png")
    var png: Data?
    if let id = chat.avatar.fileId, let backend = store?.backend,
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

  /// A new inbox item (the live "inbox" event): a notification with its own buttons.
  func inboxArrived(_ id: String) {
    guard enabled, let backend = store?.backend else { return }
    Task {
      guard let item = try? await backend.inboxItem(id), !item.read else { return }
      let c = UNMutableNotificationContent()
      c.title = item.title
      c.body = Markdown.preview(item.body, limit: 240)
      c.sound = .default
      c.threadIdentifier = "inbox"
      if item.priority == "high" { c.interruptionLevel = .timeSensitive }
      c.categoryIdentifier = inboxCategory(item.actions)
      c.userInfo = ["inboxId": item.id]
      try? await UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "inbox-\(item.id)", content: c, trigger: nil))
    }
  }

  private func inboxCategory(_ actions: [InboxItem.Action]) -> String {
    let key = "suslik.inbox." + actions.map(\.id).joined(separator: ",")
    let id = key + "|" + actions.map(\.label).joined(separator: ",")
    if inboxCategories[id] == nil {
      let reply = UNTextInputNotificationAction(identifier: "reply", title: String(localized: "Reply"), options: [],
                                                textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Message"))
      let own = actions.map { UNNotificationAction(identifier: "action:" + $0.id, title: $0.label, options: []) }
      let read = UNNotificationAction(identifier: "read", title: String(localized: "Mark as Read"), options: [])
      inboxCategories[id] = UNNotificationCategory(identifier: id, actions: own + [reply, read], intentIdentifiers: [], options: [])
      registerCategories()
    }
    return id
  }

  // MARK: clicks and buttons

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions { [.banner, .sound, .list] }

  // feature: notify.actions
  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let info = response.notification.request.content.userInfo
    let action = response.actionIdentifier
    let typed = (response as? UNTextInputNotificationResponse)?.userText
    let chatId = (info["chatId"] as? NSNumber)?.int64Value
    let messageId = (info["messageId"] as? NSNumber)?.int64Value
    let first = (info["firstMessageId"] as? NSNumber)?.int64Value
    let inboxId = info["inboxId"] as? String
    await MainActor.run {
      if let inboxId { Notifier.shared.inbox(inboxId, action: action, typed: typed) }
      else if let chatId { Notifier.shared.chat(chatId, action: action, typed: typed, messageId: messageId, first: first) }
    }
  }

  private func chat(_ chatId: Int64, action: String, typed: String?, messageId: Int64?, first: Int64?) {
    switch action {
    case "reply":
      if let typed, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        store?.send(chatId: chatId, text: typed, replyTo: messageId.map { ReplyTo(messageId: $0) })
      }
    case "read":
      Task { await store?.markRead(chatId: chatId, upTo: messageId) }
    case UNNotificationDismissActionIdentifier: break
    default:
      MainWindow.show()
      let at = first ?? messageId
      NotificationCenter.default.post(name: .suslikShow, object: DeepLink.chat(id: chatId, message: at).showTarget)
    }
  }

  private func inbox(_ id: String, action: String, typed: String?) {
    guard let backend = store?.backend else { return }
    Task {
      switch action {
      case "reply":
        if let typed, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { _ = try? await backend.inboxReply(id, text: typed) }
      case "read": try? await backend.inboxRead(id)
      case let a where a.hasPrefix("action:"): _ = try? await backend.inboxAction(id, action: String(a.dropFirst(7)))
      case UNNotificationDismissActionIdentifier: break
      default:
        MainWindow.show()
        switch try? await backend.inboxOpen(id) {
        case .chat(let c): NotificationCenter.default.post(name: .suslikShow, object: DeepLink.chat(id: c, message: nil).showTarget)
        case .target(let s): DeepLinks.open(s)
        case nil: NotificationCenter.default.post(name: .suslikShow, object: DeepLink.inbox(id: id).showTarget)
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
