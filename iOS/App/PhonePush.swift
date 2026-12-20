import SwiftUI
import UIKit
import UserNotifications
import SuslikKit
import SuslikUI

// feature: notify.push
/// What a push or one of its notifications carries: the server's strings ({ kind, chatId, messageId }, never any
/// message text) or a number put there by the app.
nonisolated struct PushInfo: Equatable, Sendable {
  var kind: String?
  var chatId: Int64?
  var messageId: Int64?

  init(kind: String? = nil, chatId: Int64? = nil, messageId: Int64? = nil) {
    self.kind = kind; self.chatId = chatId; self.messageId = messageId
  }

  init(_ info: [AnyHashable: Any]) {
    func id(_ k: String) -> Int64? {
      if let n = info[k] as? NSNumber { return n.int64Value }
      if let s = info[k] as? String { return Int64(s) }
      return nil
    }
    self.init(kind: info["kind"] as? String, chatId: id("chatId"), messageId: id("messageId"))
  }
}

/// When the iPhone asks for notifications: once, after he sends a message (he is now waiting for an answer), and only
/// when his server sends Apple push. Not at first launch, never in the demo.
enum PushAsk {
  static func shouldAsk(serverSendsApplePush: Bool, authorization: UNAuthorizationStatus, demo: Bool) -> Bool {
    serverSendsApplePush && authorization == .notDetermined && !demo
  }
}

// iOS only: Apple push for the iPhone (the Mac's Notifier posts its own notifications from the live connection, and
// has no remote notifications). A reply arrives as "New reply" with its chat; tapping opens the chat, Reply answers it
// and Mark as Read reads it, as on the Mac. Read and deleted chats lose their notifications through silent pushes.
@MainActor
final class PhonePush: NSObject, UNUserNotificationCenterDelegate {
  static let shared = PhonePush()
  // This app uses both alerts and silent updates. The signing check keeps this mode in sync with the entitlement.
  static let supportsPush = (Bundle.main.object(forInfoDictionaryKey: "UIBackgroundModes") as? [String])?
    .contains("remote-notification") == true
  /// The Mac's category name, so a reply notification has the same buttons on both.
  static let replyCategory = "suslik.reply"

  weak var model: PhoneModel?
  /// GET /api/v1/push said `apns: true` for the signed-in server.
  private(set) var serverSendsApplePush = false
  private(set) var authorization: UNAuthorizationStatus = .notDetermined
  /// The token last handed to the server, so a launch that gets the same one does not send it again.
  private var sentToken: String?
  /// The server has this iPhone's push token (feature: settings.diagnostics).
  var registered: Bool { sentToken != nil }
  private var asked = false

  private var demo: Bool { model?.demo ?? true }
  private var backend: Backend? { model?.store?.backend }

  /// At launch (the app delegate): this object answers taps, buttons and notifications that arrive in the foreground.
  func install() {
    let center = UNUserNotificationCenter.current()
    center.delegate = self
    // feature: notify.actions
    let reply = UNTextInputNotificationAction(identifier: "reply", title: String(localized: "Reply"), options: [],
                                              textInputButtonTitle: String(localized: "Send"), textInputPlaceholder: String(localized: "Message"))
    let read = UNNotificationAction(identifier: "read", title: String(localized: "Mark as Read"), options: [])
    center.setNotificationCategories([UNNotificationCategory(identifier: Self.replyCategory, actions: [reply, read], intentIdentifiers: [],
                                                             hiddenPreviewsBodyPlaceholder: String(localized: "New reply"), options: [])])
  }

  /// A signed-in session started or the app came to the front: does the server send Apple push, and if he already
  /// allowed notifications, (re)register so the server has this iPhone's current token. A server without the key,
  /// an older server or no network: nothing happens and nothing is shown.
  func refresh() async {
    guard Self.supportsPush, !demo, let backend else { serverSendsApplePush = false; return }
    authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    guard let status = try? await backend.pushStatus() else { return }
    serverSendsApplePush = status.apns
    if status.apns, authorization == .authorized || authorization == .provisional || authorization == .ephemeral {
      UIApplication.shared.registerForRemoteNotifications()
    }
  }

  /// He sent a message: the moment to ask (once), when push would actually reach him.
  func messageSent() {
    guard !asked, PushAsk.shouldAsk(serverSendsApplePush: serverSendsApplePush, authorization: authorization, demo: demo) else { return }
    asked = true
    Task {
      // Let his message settle into the chat first.
      try? await Task.sleep(for: .milliseconds(800))
      await ask()
    }
  }

  /// The system's prompt; on Allow, the token goes to the server.
  func ask(options: UNAuthorizationOptions = [.alert, .sound, .badge]) async {
    guard Self.supportsPush else { return }
    let granted = (try? await UNUserNotificationCenter.current().requestAuthorization(options: options)) ?? false
    authorization = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    if granted && (serverSendsApplePush || PhoneLaunch.current.screen?.hasPrefix("push") == true) {
      UIApplication.shared.registerForRemoteNotifications()
    }
  }

  func registered(token: Data) {
    let hex = PushStatus.hex(token)
    guard Self.supportsPush, !demo, let backend, hex != sentToken else { return }
    Task {
      do {
        try await backend.registerApplePush(token: hex)
        sentToken = hex
      } catch {
        // 501 (the key was removed) or offline: the next start tries again.
      }
    }
  }

  /// Signed out: his notifications go (the server forgets the token with the device), and the icon's number.
  func signedOut() {
    sentToken = nil
    serverSendsApplePush = false
    let center = UNUserNotificationCenter.current()
    center.removeAllDeliveredNotifications()
    center.removeAllPendingNotificationRequests()
    showBadge(0)
  }

  // feature: app.badge
  /// The number on the app's icon: the unread chats, as the Chats tab and the Mac's Dock count them (Store.unreadChats).
  /// The system shows it once he allowed notifications with their badge (asked with push, `ask`); nothing more is
  /// asked for it. The demo's made-up chats never reach the icon.
  private(set) var badge = 0

  /// The chats [store] counts as unread: the icon's number.
  static func badgeCount(_ store: Store) -> Int { store.unreadChats.count }

  func showBadge(_ count: Int) {
    let n = demo ? 0 : max(0, count)
    guard n != badge || n == 0 else { return }
    badge = n
    Task { try? await UNUserNotificationCenter.current().setBadgeCount(n) }
  }

  /// A silent push (read on another device, chat deleted): that chat's notifications go.
  func background(_ info: PushInfo) async {
    guard info.kind == "read" || info.kind == "deleted", let chatId = info.chatId else { return }
    await clear(chatId: chatId)
  }

  func clear(chatId: Int64) async {
    let center = UNUserNotificationCenter.current()
    let ids = await center.deliveredNotifications().filter { $0.request.content.threadIdentifier == "chat-\(chatId)" }.map(\.request.identifier)
    if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
  }

  /// A tap or a button on a notification.
  func respond(_ info: PushInfo, action: String, typed: String?) {
    guard let chatId = info.chatId else { return }
    switch action {
    case "reply":
      if let typed, !typed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        model?.store?.send(chatId: chatId, text: typed, replyTo: info.messageId.map { ReplyTo(messageId: $0) })
      }
    case "read":
      Task {
        await model?.store?.markRead(chatId: chatId, upTo: info.messageId)
        await clear(chatId: chatId)
      }
    case UNNotificationDismissActionIdentifier: break
    default: model?.chatRequest = chatId
    }
  }

  // MARK: UNUserNotificationCenterDelegate

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
    -> UNNotificationPresentationOptions { [.banner, .sound, .list] }

  nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
    let info = PushInfo(response.notification.request.content.userInfo)
    let action = response.actionIdentifier
    let typed = (response as? UNTextInputNotificationResponse)?.userText
    await MainActor.run { PhonePush.shared.respond(info, action: action, typed: typed) }
  }
}

// iOS only: the UIKit hooks remote notifications need (the token, silent pushes); SwiftUI has none.
final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
  func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
    PhonePush.shared.install()
    return true
  }

  func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
    PhonePush.shared.registered(token: deviceToken)
  }

  func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
    // No push on this build or device (the simulator without an account, a profile without the entitlement): the app
    // works as before, with its live connection while open.
  }

  func application(_ application: UIApplication, didReceiveRemoteNotification userInfo: [AnyHashable: Any]) async -> UIBackgroundFetchResult {
    await PhonePush.shared.background(PushInfo(userInfo))
    return .noData
  }
}
