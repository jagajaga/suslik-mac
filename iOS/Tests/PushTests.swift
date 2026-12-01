import Foundation
import Testing
import UserNotifications
import SuslikKit
@testable import Suslik

/// Apple push on the iPhone (feature: notify.push, notify.actions): what a push carries, when the app asks, and what a
/// tap or a button does.
@MainActor @Suite(.serialized) struct PushTests {
  /// The server sends its ids as strings (as to Google); the app's own notifications carry numbers.
  @Test func aPushCarriesOnlyItsKindAndIds() {
    let fromServer = PushInfo(["aps": ["alert": ["title": "Suslik", "body": "New reply"]], "kind": "message", "chatId": "101", "messageId": "9"])
    #expect(fromServer == PushInfo(kind: "message", chatId: 101, messageId: 9))
    #expect(PushInfo(["chatId": NSNumber(value: 7)]).chatId == 7)
    #expect(PushInfo(["kind": "read", "chatId": "x"]).chatId == nil)
    #expect(PushInfo([:]) == PushInfo())
  }

  /// Asked once he has sent something, only where push would reach him: never with a server without the Apple key,
  /// never again after he answered, never in the demo.
  @Test func itAsksOnlyWhenPushWouldWork() {
    #expect(PushAsk.shouldAsk(serverSendsApplePush: true, authorization: .notDetermined, demo: false))
    #expect(!PushAsk.shouldAsk(serverSendsApplePush: false, authorization: .notDetermined, demo: false))
    #expect(!PushAsk.shouldAsk(serverSendsApplePush: true, authorization: .denied, demo: false))
    #expect(!PushAsk.shouldAsk(serverSendsApplePush: true, authorization: .authorized, demo: false))
    #expect(!PushAsk.shouldAsk(serverSendsApplePush: true, authorization: .notDetermined, demo: true))
  }

  /// GET /api/v1/push: an older server has no `apns` (no push, nothing to show); the token goes as lowercase hex.
  @Test func pushStatusAndToken() throws {
    let old = try JSONDecoder().decode(PushStatus.self, from: Data(#"{"fcm":true,"registered":false}"#.utf8))
    #expect(old == PushStatus(fcm: true, apns: false, registered: false))
    let now = try JSONDecoder().decode(PushStatus.self, from: Data(#"{"fcm":false,"apns":true,"registered":true}"#.utf8))
    #expect(now.apns && now.registered)
    #expect(PushStatus.hex(Data([0x00, 0xAB, 0x0F, 0xFF])) == "00ab0fff")
  }

  /// A backend without the calls (an older server, a test double) answers "no push" and nothing breaks.
  @Test func aServerWithoutApplePushShowsNothing() async throws {
    let demo = DemoBackend(wordDelay: 0)
    #expect(try await demo.pushStatus() == PushStatus())
    let m = PhoneModel()
    m.openDemo()
    await PhonePush.shared.refresh()
    #expect(PhonePush.shared.serverSendsApplePush == false)
    PhonePush.shared.messageSent()   // no prompt: the demo, and a server without the key
  }

  /// Tapping a reply's notification opens its chat; Reply sends into it; Mark as Read reads it.
  @Test func aTapOpensTheChatAndTheButtonsWork() async throws {
    let m = PhoneModel()
    m.openDemo()
    let store = try #require(m.store)
    for _ in 0..<50 where store.chats.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    let chat = try #require(store.chats.first)
    PhonePush.shared.respond(PushInfo(kind: "message", chatId: chat.id, messageId: nil), action: UNNotificationDefaultActionIdentifier, typed: nil)
    #expect(m.chatRequest == chat.id)
    m.chatRequest = nil
    PhonePush.shared.respond(PushInfo(kind: "message", chatId: chat.id), action: UNNotificationDismissActionIdentifier, typed: nil)
    #expect(m.chatRequest == nil)
    PhonePush.shared.respond(PushInfo(kind: "message", chatId: chat.id), action: "reply", typed: "  ")
    PhonePush.shared.respond(PushInfo(kind: "message", chatId: chat.id), action: "reply", typed: "on my way")
    for _ in 0..<50 where !(store.messages[chat.id] ?? []).contains(where: { $0.text == "on my way" }) { try await Task.sleep(for: .milliseconds(100)) }
    #expect((store.messages[chat.id] ?? []).contains { $0.text == "on my way" })
    #expect((store.messages[chat.id] ?? []).filter { $0.text.trimmingCharacters(in: .whitespaces).isEmpty && $0.role == "user" }.isEmpty)
    #expect(m.chatRequest == nil, "a button does not open the app's chat")
  }
}
