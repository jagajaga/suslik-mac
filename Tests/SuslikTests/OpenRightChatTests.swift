import AppKit
import SwiftUI
import Testing
import UserNotifications
@testable import Suslik
@testable import SuslikKit
import SuslikUI

/// Links open the right chat: a link, a notification, an Inbox answer or Quick Ask opens its
/// chat once, in one window, in the account it came from; a late answer never moves him, a notice offers it. Through
/// the real callers (the notification click, the model's pairing and sign-out, Quick Ask, the Inbox page, RootView in a
/// window), on invented accounts. In MentionLayoutTests, whose tests run one at a time: the windows' chats hear the
/// process-wide demo typing. feature: deeplinks
extension MentionLayoutTests {
  /// Where his message goes now: what he sees as the chat he is in.
  static func sendsTo(_ b: AccountFixture, sourceLocation: SourceLocation = #_sourceLocation) async throws -> String? {
    let before = b.paths.filter { $0.hasPrefix("send ") }.count
    NotificationCenter.default.post(name: .suslikDemoSend, object: "Which day suits?")
    try await untilOrStop("sent", sourceLocation: sourceLocation) { b.paths.filter { $0.hasPrefix("send ") }.count > before }
    return b.paths.filter { $0.hasPrefix("send ") }.dropFirst(before).first
  }

  /// [b]'s chat [chat] is open in [host], its composer ready.
  static func showing(_ chat: Int64, _ b: AccountFixture, _ host: NSView, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    try await untilOrStop("chat \(chat) open", sourceLocation: sourceLocation) { b.paths.contains("messages \(chat)") && Self.composerReady(host) }
  }

  // MARK: held until a window takes it

  /// A chat notification clicked with no window: the window appears 0.6 s later and opens 104, once.
  @Test func aNotificationOpensItsChatOnceTheWindowAppears() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    desk.clickChat(104, of: store)
    #expect(desk.broughtForward == 1)
    // Longer than the 0.3 s the old code waited, on his clock and on the test's.
    try await Task.sleep(for: .milliseconds(600))
    desk.clock += .milliseconds(600)
    let t = desk.window(MainContent(model: model))
    try await Self.showing(104, a, t.host)
    await desk.settle()
    #expect(desk.targets == ["chat:104:1040"])
    #expect(try await Self.sendsTo(a) == "send 104")
  }

  /// A link from outside (DeepLinks) with no window open: held the same way.
  @Test func aLinkOpensItsChatOnceTheWindowAppears() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    DeepLinks.open("suslik://chat/103", requests: desk.requests)
    try await Task.sleep(for: .milliseconds(600))
    desk.clock += .milliseconds(600)
    let t = desk.window(MainContent(model: model))
    try await Self.showing(103, a, t.host)
    #expect(desk.targets.count == 1 && desk.targets.first?.hasSuffix("103") == true)
  }

  /// Two requests before any window: the newer one opens.
  @Test func theNewestRequestWins() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    desk.clickChat(102, of: store)
    desk.clickChat(104, of: store)
    let t = desk.window(MainContent(model: model))
    try await Self.showing(104, a, t.host)
    await desk.settle()
    #expect(desk.targets == ["chat:104:1040"])
  }

  /// Two windows of the account: the one the click brought forward opens it, the other stays as it was.
  @Test func oneOfTwoWindowsOpensIt() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    let one = desk.window(MainContent(model: model)), two = desk.window(MainContent(model: model))
    await until("both windows there") { Self.composerReady(one.host) && Self.composerReady(two.host) }
    desk.front = two.window
    desk.clickChat(104, of: store)
    try await Self.showing(104, a, two.host)
    await desk.settle()
    #expect(desk.shown.count == 1 && desk.shown.first?.window === two.window)
  }

  /// The main window a click brings forward is the one he is in: the key one, not the first AppKit lists.
  @Test func theKeyWindowIsBroughtForward() async throws {
    let a = AccountFixture.acorn()
    let store = Desk.store(a)
    let desk = Desk()
    defer { desk.closeAll() }
    let one = desk.window(Text("one")), two = desk.window(Text("two"))
    one.window.key = false
    two.window.key = true
    #expect(MainWindow.windows.first === one.window, "the test needs the other window listed first")
    #expect(MainWindow.front === two.window)
    one.window.key = true
    two.window.key = false
    #expect(MainWindow.front === one.window)
    _ = store
  }

  /// Not taken within 30 s of the click: dropped; the window opens on its first chat.
  @Test func aRequestNotTakenIn30SecondsIsDropped() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    desk.clickChat(104, of: store)
    desk.clock += .milliseconds(30_100)
    let t = desk.window(MainContent(model: model))
    try await Self.showing(101, a, t.host)
    await desk.settle()
    #expect(desk.targets.isEmpty)
    #expect(try await Self.sendsTo(a) == "send 101")
  }

  // MARK: late answers (N1)

  /// He clicked an Inbox notification, then typed in chat 101 before its answer came: 101 stays with his focus and his
  /// sends, a notice offers 104, and its Open goes there.
  @Test func typingMakesTheAnswerANotice() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    desk.requests.watchInput()
    defer { desk.requests.stopWatchingInput(); desk.closeAll(); store.stop() }
    let t = desk.window(MainContent(model: model))
    try await Self.showing(101, a, t.host)
    desk.front = t.window
    desk.clickInbox(of: store)
    try await untilOrStop("the server asked") { a.opens.entered == 1 }
    let focused = t.window.firstResponder
    desk.type("x", in: t.window)
    #expect(desk.requests.inputs == 1, "the key press was not counted")
    a.opens.release(.success(.chat(104)))
    try await untilOrStop("the notice") { !desk.requests.notices.isEmpty }
    await desk.settle()
    #expect(desk.targets.isEmpty)
    #expect(t.window.firstResponder === focused)
    #expect(try await Self.sendsTo(a) == "send 101")
    let notice = try #require(desk.requests.notices.values.first)
    #expect(notice.kind == .show("chat:104") && notice.words == "Plan 104 is ready")
    desk.requests.open(notice, from: store)
    try await Self.showing(104, a, t.host)
    #expect(desk.requests.notices.isEmpty && desk.targets == ["chat:104"])
    // Once chat 101's view has gone (on a busy Mac a turn later), what he sends goes to 104.
    try await untilOrStop("a message sent to 104") { try await Self.sendsTo(a) == "send 104" }
  }

  /// He did nothing: an answer within 1.5 s of the click opens; a later one is a notice.
  @Test(arguments: [(1400, false), (1600, true)])
  func aSlowAnswerIsANotice(_ ms: Int, _ late: Bool) async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    let t = desk.window(MainContent(model: model))
    try await Self.showing(101, a, t.host)
    desk.front = t.window
    desk.clickInbox(of: store)
    try await untilOrStop("the server asked") { a.opens.entered == 1 }
    desk.clock += .milliseconds(ms)
    a.opens.release(.success(.chat(104)))
    try await untilOrStop("the answer taken") { desk.finished == 1 }
    await desk.settle()
    if late {
      #expect(desk.targets.isEmpty && desk.requests.notices.count == 1)
    } else {
      try await Self.showing(104, a, t.host)
      #expect(desk.targets == ["chat:104"] && desk.requests.notices.isEmpty)
    }
  }

  /// A late https answer is offered with Open Link; nothing opens the browser by itself. On time, it does.
  @Test(arguments: [false, true])
  func aLateLinkOpensNothing(_ late: Bool) async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    var browsed: [URL] = []
    let system = Platform.openInSystem
    Platform.openInSystem = { browsed.append($0) }
    defer { Platform.openInSystem = system; desk.closeAll(); store.stop() }
    let t = desk.window(MainContent(model: model))
    try await Self.showing(101, a, t.host)
    desk.front = t.window
    desk.clickInbox(of: store)
    try await untilOrStop("the server asked") { a.opens.entered == 1 }
    if late { desk.clock += .milliseconds(1600) }
    a.opens.release(.success(.target("https://docs.example/plan")))
    try await untilOrStop("the answer taken") { desk.finished == 1 }
    if late {
      #expect(browsed.isEmpty)
      let n = try #require(desk.requests.notices.values.first)
      #expect(n.button == "Open Link" && n.words == "docs.example is ready")
    } else {
      #expect(browsed.map(\.absoluteString) == ["https://docs.example/plan"] && desk.requests.notices.isEmpty)
    }
  }

  /// A newer notification wins: the older one's answer opens nothing and says nothing.
  @Test func aNewerNotificationWins() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    let t = desk.window(MainContent(model: model))
    try await Self.showing(101, a, t.host)
    desk.front = t.window
    desk.clickInbox(of: store)
    try await untilOrStop("the server asked") { a.opens.entered == 1 }
    desk.clickChat(102, of: store)
    try await Self.showing(102, a, t.host)
    a.opens.release(.success(.chat(104)))
    try await untilOrStop("the answer taken") { desk.finished == 1 }
    await desk.settle()
    #expect(desk.targets == ["chat:102:1020"] && desk.requests.notices.isEmpty)
    #expect(try await Self.sendsTo(a) == "send 102")
  }

  /// He closed the window before the answer came: no window opens for it, and nothing waits for the next one.
  @Test func anAnswerAfterTheWindowClosedOpensNothing() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    let t = desk.window(MainContent(model: model))
    try await Self.showing(101, a, t.host)
    desk.front = t.window
    desk.clickInbox(of: store)
    try await untilOrStop("the server asked") { a.opens.entered == 1 }
    t.window.close()
    desk.front = nil
    let brought = desk.broughtForward
    a.opens.release(.success(.chat(104)))
    try await untilOrStop("the answer taken") { desk.finished == 1 }
    #expect(desk.broughtForward == brought, "the answer brought a window forward")
    #expect(desk.requests.waiting == nil && desk.requests.notices.isEmpty)
  }

  /// The Inbox page's Open, waited on with nothing done, opens however long the server and the list took; typed or
  /// clicked meanwhile, it is a notice.
  @Test(arguments: [false, true])
  func theInboxPagesOpenIsJudgedByInputOnly(_ touched: Bool) async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    let t = desk.window(MainContent(model: model))
    try await Self.showing(101, a, t.host)
    desk.front = t.window
    let sections = Sections(store: store, requests: desk.requests)
    let opening = Task { await sections.open(InboxItem(id: "i1", title: "A question", createdAt: 1_800_000_000)) }
    try await untilOrStop("the server asked") { a.opens.entered == 1 }
    desk.clock += .seconds(5)
    if touched { desk.requests.input() }
    a.opens.release(.success(.chat(104)))
    await opening.value
    await desk.settle()
    if touched {
      #expect(desk.targets.isEmpty && desk.requests.notices.count == 1)
    } else {
      try await Self.showing(104, a, t.host)
      #expect(desk.targets == ["chat:104"])
    }
  }

  // MARK: the account (M3, M4)

  /// Paired from acorn to birch while 104 waits: birch's window is a new one, on its first chat, with nothing of
  /// acorn's, and the request is gone.
  @Test func pairingDropsWhatWaitedAndStartsANewWindow() async throws {
    let a = AccountFixture.acorn(), b = AccountFixture.birch()
    let desk = Desk(), model = desk.model([a, b])
    model.launch(with: a.session)
    let old = try #require(model.store)
    defer { desk.closeAll(); old.stop(); model.store?.stop() }
    let t = desk.window(MainContent(model: model))
    try await Self.showing(101, a, t.host)
    desk.front = t.window
    desk.clickChat(103, of: old)
    try await Self.showing(103, a, t.host)
    // One more asked for in another window, which has not taken it yet.
    desk.front = desk.window(Text("another window")).window
    desk.clickChat(104, of: old)
    #expect(desk.requests.waiting == "chat:104:1040")
    model.pendingPair = pairLink(b)
    await model.confirmPair()
    let new = try #require(model.store)
    #expect(new !== old && desk.requests.waiting == nil)
    try await Self.showing(101, b, t.host)
    await desk.settle()
    #expect(!b.paths.contains("messages 103") && !b.paths.contains("messages 104"), "birch opened acorn's chat")
    #expect(try await Self.sendsTo(b) == "send 101")
  }

  /// Signing out drops what waited; so does a click whose answer comes after it.
  @Test func signingOutDropsWhatWaited() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { store.stop() }
    desk.clickChat(104, of: store)
    desk.clickInbox(of: store)
    try await untilOrStop("the server asked") { a.opens.entered == 1 }
    model.signOut()
    try await untilOrStop("signed out") { model.store == nil }
    #expect(desk.requests.waiting == nil)
    a.opens.release(.success(.chat(104)))
    try await untilOrStop("the answer taken") { desk.finished == 1 }
    #expect(desk.requests.waiting == nil && desk.requests.notices.isEmpty)
  }

  /// An Inbox click whose answer comes after pairing with birch opens nothing in birch.
  @Test func anAnswerAfterPairingOpensNothing() async throws {
    let a = AccountFixture.acorn(), b = AccountFixture.birch()
    let desk = Desk(), model = desk.model([a, b])
    model.launch(with: a.session)
    let old = try #require(model.store)
    defer { old.stop(); model.store?.stop() }
    desk.clickInbox(of: old)
    try await untilOrStop("the server asked") { a.opens.entered == 1 }
    model.pendingPair = pairLink(b)
    await model.confirmPair()
    a.opens.release(.success(.chat(104)))
    try await untilOrStop("the answer taken") { desk.finished == 1 }
    #expect(desk.requests.waiting == nil && desk.requests.notices.isEmpty)
  }

  /// A window of acorn's still on screen takes nothing asked for in birch.
  @Test func anotherAccountsWindowTakesNothing() async throws {
    let a = AccountFixture.acorn(), b = AccountFixture.birch()
    let desk = Desk(), model = desk.model([a, b])
    let acorn = Desk.store(a)
    model.launch(with: b.session)
    let birch = try #require(model.store)
    acorn.start()
    defer { desk.closeAll(); birch.stop(); acorn.stop() }
    let t = desk.root(acorn)
    try await Self.showing(101, a, t.host)
    desk.front = t.window
    desk.clickChat(104, of: birch)
    await desk.settle()
    try await Task.sleep(for: .milliseconds(300))
    #expect(desk.targets.isEmpty && desk.requests.waiting == "chat:104:1040", "acorn's window took birch's chat")
  }

  /// The session the app starts with keeps what a click asked for before it was restored.
  @Test func theLaunchRestoreKeepsTheRequest() async throws {
    let a = AccountFixture.acorn()
    let desk = Desk(), model = desk.model([a])
    desk.requests.ask("chat:104")
    model.launch(with: a.session)
    let store = try #require(model.store)
    defer { desk.closeAll(); store.stop() }
    let t = desk.window(MainContent(model: model))
    try await Self.showing(104, a, t.host)
    #expect(desk.targets == ["chat:104"])
  }

  /// The window's identity is the store's own: a store built after another was freed is a new window still (a
  /// reused address made the same identity, and kept the last account's window).
  @Test func aNewStoreIsANewWindowEvenAtTheSameAddress() {
    let a = AccountFixture.acorn()
    var seen: Set<AnyHashable> = []
    for _ in 0..<40 {
      let id = autoreleasepool { MainContent.identity(of: Desk.store(a)) }
      #expect(!seen.contains(id), "two stores had one identity")
      seen.insert(id)
    }
  }

  /// The Ask panel goes with its account; one left open over the change opens nothing in the new one.
  @Test func theAskPanelGoesWithItsAccount() async throws {
    let a = AccountFixture.acorn(), b = AccountFixture.birch()
    let desk = Desk(), model = desk.model([a, b])
    model.launch(with: a.session)
    let old = try #require(model.store)
    defer { old.stop(); model.store?.stop() }
    model.quickAsk.show(store: old)
    let panel = try #require(model.quickAsk.panel)
    #expect(panel.isVisible)
    model.pendingPair = pairLink(b)
    await model.confirmPair()
    #expect(!panel.isVisible && model.quickAsk.panel == nil)
    // A panel of acorn's that outlived it: its Open in Suslik (⌘↩) asks for nothing in birch.
    var closed = 0
    let stale = QuickAskPanel(contentRect: NSRect(x: 0, y: 0, width: 700, height: 560), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    stale.isReleasedWhenClosed = false
    stale.contentView = NSHostingView(rootView: QuickAskView(store: old, requests: desk.requests, initial: "Which day suits?", close: { closed += 1 }))
    stale.makeKeyAndOrderFront(nil)
    defer { stale.close(); panel.close() }
    try await untilOrStop("its chat made") { a.paths.contains("send 105") }
    let key = try #require(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: stale.windowNumber,
                                            context: nil, characters: "\r", charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    try await untilOrStop("Open in Suslik pressed") { closed > 0 || (stale.performKeyEquivalent(with: key) && closed > 0) }
    #expect(desk.requests.waiting == nil, "acorn's chat asked for in birch")
  }

  // MARK: the notification's account (M6)

  /// acorn's notification (or one that names no account) while birch is signed in: the window only; nothing sent,
  /// read or done; a typed reply comes back as "Reply not sent" with its text.
  @Test(arguments: [true, false])
  func anotherAccountsNotificationDoesNothing(_ stamped: Bool) async throws {
    let a = AccountFixture.acorn(), b = AccountFixture.birch()
    let desk = Desk(), model = desk.model([a, b])
    let acorn = Desk.store(a)
    model.launch(with: b.session)
    let birch = try #require(model.store)
    defer { birch.stop() }
    let from = stamped ? acorn : nil
    desk.clickChat(104, of: from)
    #expect(desk.broughtForward == 1 && desk.requests.waiting == nil)
    desk.clickChat(104, of: from, action: "reply", typed: "Thursday works")
    desk.clickChat(104, of: from, action: "read")
    desk.clickInbox(of: from)
    desk.clickInbox(of: from, action: "action:approve")
    desk.clickInbox(of: from, action: "reply", typed: "Friday then")
    desk.clickInbox(of: from, action: "read")
    try await untilOrStop("both replies given back") { desk.delivered.count == 2 }
    try await Task.sleep(for: .milliseconds(200))
    #expect(b.paths.allSatisfy { !$0.hasPrefix("send") && !$0.hasPrefix("read") && !$0.contains("/inbox/i1/") }, "\(b.paths)")
    #expect(desk.delivered.map(\.content.title) == ["Reply not sent", "Reply not sent"])
    #expect(desk.delivered.map(\.content.body) == ["Thursday works", "Friday then"])
    #expect(desk.requests.waiting == nil && desk.broughtForward == 2)
    // The same clicks in birch's own notification act.
    desk.clickChat(104, of: birch, action: "reply", typed: "Thursday works")
    desk.clickInbox(of: birch, action: "action:approve")
    try await untilOrStop("sent in birch") { b.paths.contains("send 104") && b.paths.contains("POST api/v1/inbox/i1/action") }
  }

  /// A reply's notification carries its account's sign-in, and is not made once the account changed while its
  /// picture loaded.
  @Test func aNotificationIsMadeOnlyInItsAccount() async throws {
    let a = AccountFixture.acorn(), b = AccountFixture.birch()
    let desk = Desk(), model = desk.model([a, b])
    model.launch(with: a.session)
    let old = try #require(model.store)
    defer { old.stop(); model.store?.stop() }
    let chat = Chat(id: 104, title: "Plan 104", updatedAt: 1_800_000_000)
    let message = Message(id: 1041, chatId: 104, role: "assistant", text: "Thursday at ten.", date: 1_800_000_001)
    desk.notifier.botReplied(chat: chat, message: message, shown: false, in: old)
    try await untilOrStop("made") { desk.delivered.count == 1 }
    #expect(desk.delivered.first?.content.userInfo["signIn"] as? String == old.session.signInId)
    desk.pictures = Held()
    desk.notifier.botReplied(chat: chat, message: Message(id: 1042, chatId: 104, role: "assistant", text: "Or Friday.", date: 1_800_000_002), shown: false, in: old)
    try await untilOrStop("its picture asked") { desk.pictures?.entered == 1 }
    model.pendingPair = pairLink(b)
    await model.confirmPair()
    desk.pictures?.release(.success(0))
    try await Task.sleep(for: .milliseconds(300))
    #expect(desk.delivered.count == 1, "acorn's reply was announced in birch")
    // An Inbox item likewise: the sign-in of the account it came from.
    desk.notifier.inboxArrived("i1", in: try #require(model.store))
    try await untilOrStop("the Inbox item made") { desk.delivered.count == 2 }
    #expect(desk.delivered.last?.content.userInfo["signIn"] as? String == model.store?.session.signInId)
  }
}

extension Desk {
  /// Everything already queued on the main queue, and the view updates it caused, has run.
  func settle() async {
    for _ in 0..<3 {
      await withCheckedContinuation { c in DispatchQueue.main.async { c.resume() } }
      CATransaction.flush()
    }
  }
}
