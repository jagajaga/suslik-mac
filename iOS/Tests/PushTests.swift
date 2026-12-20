import Foundation
import SwiftUI
import Testing
import UIKit
import UserNotifications
import SuslikKit
@testable import Suslik

/// Apple push on the iPhone (feature: notify.push, notify.actions): what a push carries, when the app asks, and what a
/// tap or a button does.
@MainActor @Suite(.serialized) struct PushTests {
  @Test func thisBuildSkipsApplePush() async {
    #expect(!PhonePush.supportsPush)
    let push = PhonePush()
    await push.ask()
    #expect(push.authorization == .notDetermined)
    #expect(!push.registered)
  }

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

  // feature: deeplinks
  /// A change of account drops every place the last one asked to open: pairing from acorn to birch with a chat, a
  /// note, a person and a Settings page waiting opens none of them in birch (invented servers).
  @Test func pairingDropsWhatTheLastAccountAskedFor() async throws {
    let m = PhoneModel()
    m.persists = false
    m.backendFor = { _ in DemoBackend(wordDelay: 0) }
    m.pairer = { link, _ in Session(server: link.server, token: "birch-token", ownerName: "Owner", botName: "Bot") }
    m.open(Session(server: "https://a.example", token: "acorn-token", ownerName: "Owner", botName: "Bot"), backend: DemoBackend(wordDelay: 0), persist: false)
    let old = try #require(m.store)
    m.chatRequest = 104
    m.noteRequest = NoteRequest(target: .vault("Plans/Trip.md"))
    m.personRequest = PersonRoute(id: "p_101")
    m.settingsRequest = SettingsRequest(page: "devices")
    m.pendingPair = PairLink(string: "suslik://pair?server=https%3A%2F%2Fb.example&code=K7M2QX9P")!
    await m.confirmPair()
    let new = try #require(m.store)
    #expect(new !== old && new.session.server == "https://b.example")
    #expect(m.chatRequest == nil && m.noteRequest == nil && m.personRequest == nil && m.settingsRequest == nil)
    // The same account's store kept: what it asked for stays.
    m.chatRequest = 102
    m.store = new
    #expect(m.chatRequest == 102)
    old.stop(); new.stop()
  }

  /// A tap made before the app's root exists (it started the app): the root opens its chat when it appears.
  @Test func aTapBeforeTheRootExistsOpensItsChat() async throws {
    let m = PhoneModel()
    m.openDemo()
    let store = try #require(m.store)
    defer { store.stop() }
    for _ in 0..<50 where store.chats.isEmpty { try await Task.sleep(for: .milliseconds(100)) }
    let chat = try #require(store.chats.first)
    PhonePush.shared.respond(PushInfo(kind: "message", chatId: chat.id, messageId: nil), action: UNNotificationDefaultActionIdentifier, typed: nil)
    #expect(m.chatRequest == chat.id)
    let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 844))
    window.rootViewController = UIHostingController(rootView: PhoneRoot(model: m, store: store).environment(\.backend, store.backend))
    window.makeKeyAndVisible()
    defer { window.isHidden = true }
    for _ in 0..<50 where m.chatRequest != nil { try await Task.sleep(for: .milliseconds(100)) }
    #expect(m.chatRequest == nil, "the root never took the tap made before it")
  }
}
