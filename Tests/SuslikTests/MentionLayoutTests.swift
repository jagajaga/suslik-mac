import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// @-mentions on screen: the composer's tokens behave as one piece, the picker's chips fit its narrowest width (Russian
/// too), the owner's bubble shows exactly his text with the mentions as links. `SUSLIK_SNAPSHOTS=DIR swift test --filter
/// mentionSnapshots` draws the picker and a bubble offscreen, light and dark, at two widths.
@MainActor @Suite(.serialized) struct MentionLayoutTests {
  final class Box {
    var text = ""
    var mentions: [Mention] = []
    var height: CGFloat = 0
    var anchor: CGFloat = 0
    var sent = 0
  }

  nonisolated static let marcus = MentionItem(find: FindItem(type: "person", ref: "person:p_marcus", title: "Marcus Fairweather"))

  func field(_ box: Box, picker: MentionPickerModel) -> (ComposerField.Coordinator, ComposerTextView, NSWindow) {
    let f = ComposerField(text: Binding(get: { box.text }, set: { box.text = $0 }), mentions: Binding(get: { box.mentions }, set: { box.mentions = $0 }),
                          height: Binding(get: { box.height }, set: { box.height = $0 }), anchor: Binding(get: { box.anchor }, set: { box.anchor = $0 }),
                          placeholder: "Message", enabled: true, chatId: 7, picker: picker, control: ComposerControl(),
                          submit: { box.sent += 1 }, upInEmpty: { nil })
    let c = f.makeCoordinator()
    let scroll = ComposerField.makeScroll(c, placeholder: "Message")
    let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 80), styleMask: [.titled], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    scroll.frame = NSRect(x: 0, y: 0, width: 400, height: 60)
    w.contentView?.addSubview(scroll)
    let tv = c.view!
    tv.frame = NSRect(x: 0, y: 0, width: 400, height: 60)
    w.makeFirstResponder(tv)
    return (c, tv, w)
  }

  @Test func typingAtOpensThePickerAndATokenIsOnePiece() async {
    let box = Box()
    let picker = MentionPickerModel(search: { q, _, chat in
      #expect(chat == 7)
      return MentionResults(text: q, items: [MentionLayoutTests.marcus])
    }, sleep: { _ in })
    let (c, tv, w) = field(box, picker: picker)
    defer { w.close() }
    tv.insertText("hi @dm", replacementRange: tv.selectedRange())
    #expect(picker.isOpen)
    #expect(picker.query == "dm")
    #expect(box.anchor > 0, "the picker opens at the @, not at the field's edge")
    await picker.settle()
    // Return inserts the chosen one (it does not send).
    tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    #expect(box.sent == 0)
    #expect(tv.string == "hi @Marcus Fairweather ")
    #expect(box.text == "hi @Marcus Fairweather ")
    #expect(box.mentions == [Mention(type: "person", ref: "person:p_marcus", label: "Marcus Fairweather", offset: 3, length: 19)])
    #expect(!picker.isOpen)
    // Typed after it: plain text, not part of the token.
    tv.insertText("ok", replacementRange: tv.selectedRange())
    #expect(box.mentions.first?.length == 19)
    // ← from after the token's end goes before it, in one step.
    tv.setSelectedRange(NSRange(location: 22, length: 0))
    tv.moveLeft(nil)
    #expect(tv.selectedRange().location == 3)
    // One Backspace right after the token removes all of it.
    tv.setSelectedRange(NSRange(location: 22, length: 0))
    tv.deleteBackward(nil)
    #expect(tv.string == "hi  ok")
    #expect(box.mentions.isEmpty)
    // Return with the picker closed sends.
    tv.doCommand(by: #selector(NSResponder.insertNewline(_:)))
    #expect(box.sent == 1)
    _ = c
  }

  @Test func escapeKeepsItClosedForThatAt() async {
    let box = Box()
    let picker = MentionPickerModel(search: { q, _, _ in MentionResults(text: q, items: [MentionLayoutTests.marcus]) }, sleep: { _ in })
    let (_, tv, w) = field(box, picker: picker)
    defer { w.close() }
    tv.insertText("@d", replacementRange: tv.selectedRange())
    #expect(picker.isOpen)
    tv.doCommand(by: #selector(NSResponder.cancelOperation(_:)))
    #expect(!picker.isOpen)
    tv.insertText("m", replacementRange: tv.selectedRange())
    #expect(!picker.isOpen, "still the same @")
    tv.insertText(" @", replacementRange: tv.selectedRange())
    #expect(picker.isOpen, "a new @ opens it again")
  }

  @Test func noPickerInAnEmailOrWhileComposing() {
    let box = Box()
    let picker = MentionPickerModel(search: { q, _, _ in MentionResults(text: q) }, sleep: { _ in })
    let (_, tv, w) = field(box, picker: picker)
    defer { w.close() }
    tv.insertText("mail me@example", replacementRange: tv.selectedRange())
    #expect(!picker.isOpen)
  }

  @Test func loadedDraftsKeepTheirTokens() {
    let box = Box()
    let picker = MentionPickerModel(search: { q, _, _ in MentionResults(text: q) }, sleep: { _ in })
    let (c, tv, w) = field(box, picker: picker)
    defer { w.close() }
    let m = Mention(ref: "meeting:rec_kickoff", label: "Kick-off meeting", offset: 4, length: 17, t: 115)
    c.load(text: "See @Kick-off meeting", mentions: [m])
    #expect(MentionText.serialize(tv.textStorage!).mentions.first?.t == 115)
    // Drawn as a token: the accent colour and a pill behind it.
    let attrs = tv.textStorage!.attributes(at: 6, effectiveRange: nil)
    #expect(attrs[MentionLook.fill] != nil)
    #expect((attrs[.foregroundColor] as? NSColor) == NSColor.controlAccentColor)
    #expect(tv.textStorage!.attribute(MentionLook.fill, at: 1, effectiveRange: nil) == nil)
  }

  /// The chips fit the picker at its narrowest (a 380-point chat: a 340-point composer), whichever is lit.
  @Test func chipsFitTheNarrowestPicker() {
    let narrowest = MentionPlacement.width(within: 340, preferred: MentionPicker.width) - 16
    for lit in [nil] + MentionRef.types.map(Optional.init) {
      let chips = MentionChips(types: MentionRef.types, lit: lit, choose: { _ in })
      let host = NSHostingView(rootView: chips.fixedSize())
      let w = host.fittingSize.width
      #expect(w <= narrowest, "\(lit ?? "all") lit: \(w) > \(narrowest)")
    }
  }

  /// The owner's bubble shows his text exactly (the Markdown links around mentions add nothing he did not write),
  /// with each mention a link to what it names and drawn as a token.
  @Test func theBubbleShowsTheTextWithTokens() {
    let text = "Prep me for @Marcus Fairweather and @Q3 [draft] *plan*.pdf — **today**"
    let ms = [Mention(ref: "person:p_marcus", label: "Marcus Fairweather", offset: 12, length: 19, deepLink: "suslik://person/p_marcus"),
              Mention(ref: "file:f_1", label: "Q3 [draft] *plan*.pdf", offset: 36, length: 22, deepLink: "suslik://file/f_1")]
    var m = Message(id: 1, chatId: 1, role: "user", text: text, date: 0)
    m.mentions = ms
    for width in [260, 480] as [CGFloat] {
      let layout = TextLayout.make(TextSpec(message: m, scale: 1, loaded: []), width: width, images: [:])
      let s = layout.storage
      #expect(s.string == "Prep me for @Marcus Fairweather and @Q3 [draft] *plan*.pdf — today")
      let ns = s.string as NSString
      for (mention, url) in zip(ms, ["suslik://person/p_marcus", "suslik://file/f_1"]) {
        let r = ns.range(of: mention.token)
        #expect(r.location != NSNotFound)
        var eff = NSRange()
        let link = s.attribute(MentionLook.link, at: r.location, effectiveRange: &eff)
        #expect((link as? URL)?.absoluteString == url)
        #expect(eff == r, "the link covers exactly the token")
        #expect(s.attribute(.link, at: r.location, effectiveRange: nil) == nil, "not underlined as the bubble's links are")
        #expect(s.attribute(MentionLook.fill, at: r.location, effectiveRange: nil) != nil)
      }
      #expect(layout.size.width <= width + 0.5)
    }
    // A range that does not match the text: plain, no link.
    var bad = m; bad.mentions = [ms[0].shifted(by: 1)]
    let plain = TextLayout.make(TextSpec(message: bad, scale: 1, loaded: []), width: 400, images: [:]).storage
    #expect(plain.attribute(MentionLook.link, at: 13, effectiveRange: nil) == nil)
  }

  /// A click on a token in his bubble opens it; a click elsewhere in the text does not.
  @Test func aClickOnATokenOpensIt() {
    let text = "Ask @Marcus Fairweather now"
    var m = Message(id: 1, chatId: 1, role: "user", text: text, date: 0)
    m.mentions = [Mention(ref: "person:p_marcus", label: "Marcus Fairweather", offset: 4, length: 19, deepLink: "suslik://person/p_marcus")]
    let layout = TextLayout.make(TextSpec(message: m, scale: 1, loaded: []), width: 400, images: [:])
    let v = MessageTextView(frame: NSRect(origin: .zero, size: layout.size))
    v.adopt(layout)
    let lm = v.layoutManager!, tc = v.textContainer!
    let token = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: NSRange(location: 8, length: 1), actualCharacterRange: nil), in: tc)
    #expect(v.mentionLink(at: NSPoint(x: token.midX, y: token.midY))?.absoluteString == "suslik://person/p_marcus")
    let ask = lm.boundingRect(forGlyphRange: lm.glyphRange(forCharacterRange: NSRange(location: 1, length: 1), actualCharacterRange: nil), in: tc)
    #expect(v.mentionLink(at: NSPoint(x: ask.midX, y: ask.midY)) == nil)
  }

  /// In the chat list, his message with mentions is a bubble with its text (the Looks run showed a gap instead).
  @Test func aMessageWithMentionsIsDrawnInTheList() async throws {
    for width in [560, 900] as [CGFloat] {
      let h = ChatListTests.Harness(width: width, height: 600)
      var messages = Array(ChatListTests.messages(6))
      let text = "Prep me for @Marcus Fairweather and the @Kick-off meeting"
      var m = Message(id: (messages.last?.id ?? 0) + 1, chatId: ChatListTests.chat.id, role: "user", text: text, date: (messages.last?.date ?? 0) + 60)
      m.delivery = "sent"
      m.mentions = [Mention(ref: "person:p_marcus", label: "Marcus Fairweather", offset: 12, length: 19, deepLink: "suslik://person/p_marcus"),
                    Mention(ref: "meeting:rec_kickoff", label: "Kick-off meeting", offset: 40, length: 17, deepLink: "suslik://meeting/rec_kickoff")]
      messages.append(m)
      await h.show(messages, request: ScrollRequest(message: nil, animated: false))
      let it = try #require(h.messageItems.first { $0.message.id == m.id })
      #expect(it.geometry.bubble != nil, "width \(width)")
      #expect((it.geometry.text?.height ?? 0) > 10, "width \(width)")
      #expect(it.text?.storage.string == text)
      if let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] {
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        h.list.container.layoutSubtreeIfNeeded(); h.window.displayIfNeeded()
        let v = h.list.container
        if let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
          v.cacheDisplay(in: v.bounds, to: rep)
          try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/mention-list-\(Int(width)).png"))
        }
      }
    }
  }

  /// The whole composer in a window, "@fairw" typed into it as from the keyboard: the picker opens over the composer at
  /// the "@" (SUSLIK_SNAPSHOTS only: to look at).
  @Test func composerSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let demo = DemoBackend(wordDelay: 0)
    for (width, typed) in [(380, "Prep me for @fairw"), (720, "Prep me for @fairw"), (720, "A long line before it, then the mention near the end @kick")] as [(CGFloat, String)] {
      let picker = MentionPickerModel(backend: demo)
      picker.debounce = 0
      let root = ComposerHarness(picker: picker).frame(width: width, height: 480).background(Color(nsColor: .windowBackgroundColor))
      let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 480), styleMask: [.titled], backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      let host = NSHostingView(rootView: root)
      w.contentView = host
      host.layoutSubtreeIfNeeded()
      await until("the composer in the window at \(width)") { Self.composerReady(host) }
      NotificationCenter.default.post(name: .suslikDemoType, object: typed)
      // (Typed a key every 0.04 s: the picture is taken once it all went in.)
      try? await Task.sleep(nanoseconds: UInt64(Double(typed.count) * 0.04e9) + 600_000_000)
      await until("\(typed) at \(width) opens the picker") { picker.isOpen }
      host.layoutSubtreeIfNeeded()
      if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
        host.cacheDisplay(in: host.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/mention-composer-\(Int(width))-\(typed.count).png"))
      }
      w.close()
    }
  }

  /// The real chat view (the demo's store), "@fairw" typed into its composer: the picker opens with results and stays
  /// open until he picks (the Looks run showed it closing by itself and its search never answering).
  @Test(arguments: [CGSize(width: 760, height: 560), CGSize(width: 400, height: 520), CGSize(width: 900, height: 330)])
  func thePickerInTheChatView(_ size: CGSize) async throws {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("mention-chatview-\(UUID().uuidString).txt")
    Screenshots.logURL = log
    defer { Screenshots.logURL = nil }
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await store.refresh()
    let chat = try #require(store.chat(104))
    var inspector: InspectorTarget? = nil
    let view = ChatView(store: store, chat: chat, inspector: Binding(get: { inspector }, set: { inspector = $0 })).frame(width: size.width, height: size.height)
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view)
    w.contentView = host
    w.makeKeyAndOrderFront(nil)
    await until("the composer in the window") { Self.composerReady(host) }
    let picker = try #require(Self.picker(in: host))
    NotificationCenter.default.post(name: .suslikDemoType, object: "Prep me for @fairw")
    // Typed letter by letter, then searched: open with its rows takes about 2 s, longer while the Mac is busy with the
    // other runner's build (2.2 s of sleep was red so). Until the whole query is answered and it shows two rows.
    let rows = 36 + 30 + 2 * MentionPicker.rowHeight
    await until("the picker's answer for fairw") { picker.answered == "|fairw" && !picker.items.isEmpty }
    await until("the picker shows two rows") { (MentionPickerHost.frame(of: picker)?.height ?? 0) >= rows }
    let lines = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    let at = try #require(lines.split(separator: "\n").last { $0.contains("mention: picker at") }.map(String.init), "never laid out")
    let f = try #require(MentionPickerHost.frame(of: picker))
    // What he sees: the picker whole inside the chat, standing over the composer (not covering it), its rows showing.
    #expect(f.minY >= 0, "\(size): cut off at the top: \(at)")
    #expect(f.minX >= 0 && f.maxX <= size.width, "\(size): \(at)")
    #expect(f.height >= rows, "\(size): at least two rows: \(at)")
    #expect(at.contains("composer"))
    if let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"], let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      host.cacheDisplay(in: host.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/mention-chatview-\(Int(size.width))x\(Int(size.height)).png"))
    }
    w.close()
  }

  /// Picked with Return twice, then sent: the composer shows two tokens, the sent message keeps both mentions.
  @Test(arguments: [CGSize(width: 760, height: 560), CGSize(width: 420, height: 560)])
  func pickAndSendInTheChatView(_ size: CGSize) async throws {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await store.refresh()
    let chat = try #require(store.chat(104))
    var inspector: InspectorTarget? = nil
    let view = ChatView(store: store, chat: chat, inspector: Binding(get: { inspector }, set: { inspector = $0 })).frame(width: size.width, height: size.height)
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: view)
    w.contentView = host
    w.makeKeyAndOrderFront(nil)
    let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"]
    func shot(_ name: String) throws {
      guard let dir, let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
      try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
      host.cacheDisplay(in: host.bounds, to: rep)
      try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(dir)/mention-\(name)-\(Int(size.width)).png"))
    }
    await until("the composer in the window") { Self.composerReady(host) }
    let picker = try #require(Self.picker(in: host))
    // Return picks the row he sees: each query is typed, then Return once its rows are shown (a fixed 1.5 s was red
    // while the Mac was busy: the Return came before the rows and "@fairw" went out as typed).
    for (typed, query, ref) in [("Prep me for @fairw", "|fairw", "person:p_marcus"), ("⏎and the @kick", "|kick", "meeting:rec_kickoff")] {
      NotificationCenter.default.post(name: .suslikDemoType, object: typed)
      await until("\(query) answered") { picker.answered == query && picker.items.first?.ref == ref }
      #expect(picker.items.first?.ref == ref, "\(typed): \(picker.answered ?? "-") \(picker.items.map(\.ref))")
    }
    NotificationCenter.default.post(name: .suslikDemoType, object: "⏎")
    try? await Task.sleep(nanoseconds: 600_000_000)
    try shot("tokens")
    let before = store.messages[104]?.last { !$0.fromBot }?.id
    NotificationCenter.default.post(name: .suslikDemoType, object: "⏎")
    await until("the message sent") { store.messages[104]?.last { !$0.fromBot }.map { $0.id != before } == true }
    let sent = try #require(store.messages[104]?.last { !$0.fromBot })
    #expect(sent.text == "Prep me for @Marcus Fairweather and the @Kick-off meeting")
    #expect(sent.mentions.map(\.ref) == ["person:p_marcus", "meeting:rec_kickoff"])
    try shot("sent")
    w.close()
  }

  /// The same in the whole window (sidebar, list, chat), after a long message was sent in that chat, as the Looks run
  /// does it: the picker must stay open.
  /// A chat view whose window was closed lives on until a later turn of the run loop: on a busy Mac into the next test,
  /// which then typed into both. The closed one picked from its own picker, sent, and its picker's answer stood in for
  /// the shown one's (pickAndSendInTheChatView sent "and the @Kick-off meeting" alone; thePickerInTheChatView was
  /// "never laid out"). Here it is kept alive on purpose: only the chat on screen takes the typing.
  @Test func aClosedChatViewTakesNoTyping() async throws {
    func chatWindow(_ size: CGSize) async throws -> (store: Store, window: NSWindow, host: NSView) {
      let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
      await store.refresh()
      let chat = try #require(store.chat(104))
      var inspector: InspectorTarget? = nil
      let view = ChatView(store: store, chat: chat, inspector: Binding(get: { inspector }, set: { inspector = $0 })).frame(width: size.width, height: size.height)
      let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
      w.isReleasedWhenClosed = false
      let host = NSHostingView(rootView: view)
      w.contentView = host
      w.makeKeyAndOrderFront(nil)
      await until("the composer in the window") { Self.composerReady(host) }
      return (store, w, host)
    }
    let closed = try await chatWindow(CGSize(width: 900, height: 330))
    closed.window.close()
    let shown = try await chatWindow(CGSize(width: 760, height: 560))
    NotificationCenter.default.post(name: .suslikDemoType, object: "Prep me for @fairw")
    await until("typed into the chat shown") { shown.store.drafts[104]?.text == "Prep me for @fairw" }
    let picker = try #require(Self.picker(in: shown.host))
    await until("its picker's answer") { picker.answered == "|fairw" }
    // Typed a key per turn of the run loop into both alike: by now the closed one would have it all.
    #expect((closed.store.drafts[104]?.text ?? "") == "", "the closed chat took the typing")
    NotificationCenter.default.post(name: .suslikDemoType, object: "⏎")
    await until("the name picked") { shown.store.drafts[104]?.text.contains("@Marcus Fairweather") == true }
    NotificationCenter.default.post(name: .suslikDemoType, object: "⏎")
    await until("sent from the chat shown") { shown.store.messages[104]?.last { !$0.fromBot }?.text == "Prep me for @Marcus Fairweather" }
    #expect(closed.store.messages[104]?.contains { !$0.fromBot && $0.text.contains("Marcus") } != true, "the closed chat sent")
    shown.window.close()
    withExtendedLifetime(closed) {}
  }

  @Test(arguments: [CGSize(width: 1180, height: 780), CGSize(width: 900, height: 640)])
  func thePickerInTheWindow(_ size: CGSize) async throws {
    let log = FileManager.default.temporaryDirectory.appendingPathComponent("mention-root-\(UUID().uuidString).txt")
    Screenshots.logURL = log
    defer { Screenshots.logURL = nil }
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0.005), outbox: Outbox(url: nil))
    store.start()
    let w = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.isReleasedWhenClosed = false
    let host = NSHostingView(rootView: RootView(store: store, signOut: {}))
    host.sizingOptions = []
    w.contentView = host
    w.setContentSize(size)
    w.makeKeyAndOrderFront(nil)
    // Asked for until it is open, not once after 2 s: on a busy Mac the window had not loaded its chats (or listened)
    // by then, the one request went nowhere, and the composer never came (2026-12-05, 900×640). Open is its composer
    // in the window and its history in (a composer alone may be another chat's). Showing a chat again is that chat.
    var asked = ContinuousClock.now - .seconds(10)
    await until("chat 104's composer in the window") {
      if Self.composerReady(host), store.messages[104]?.isEmpty == false { return true }
      if store.chat(104) != nil, ContinuousClock.now - asked > .seconds(2) {
        NotificationCenter.default.post(name: .suslikShow, object: "chat:104")
        asked = ContinuousClock.now
      }
      return false
    }
    try? await Task.sleep(nanoseconds: 1_500_000_000)
    let sentBefore = store.messages[104]?.last { !$0.fromBot }?.id
    NotificationCenter.default.post(name: .suslikDemoSend, object: "Three things about the list before Friday.")
    await until("the long message sent") { store.messages[104]?.last { !$0.fromBot }.map { $0.id != sentBefore } == true }
    // Its answer streams in meanwhile (what reloaded the field): waited for to the end, not for 4 s.
    await until("the answer to the long message") {
      guard let list = store.messages[104], let mine = list.lastIndex(where: { !$0.fromBot }) else { return false }
      return list[(mine + 1)...].contains { $0.fromBot && !$0.streaming }
    }
    NotificationCenter.default.post(name: .suslikDemoType, object: "Prep me for @fairw")
    // Typed and searched before the next key, as he would (2.2 s of sleep before; on a busy Mac the "x" came first).
    let picker = try #require(Self.picker(in: host))
    await until("the picker's answer for fairw") { picker.answered == "|fairw" && !picker.items.isEmpty }
    NotificationCenter.default.post(name: .suslikDemoType, object: "x")
    func logged() -> String { (try? String(contentsOf: log, encoding: .utf8)) ?? "" }
    await until("the x typed") { logged().contains("typed x ") }
    let lines = logged()
    if let keep = ProcessInfo.processInfo.environment["MENTION_LOG"] { try? lines.write(toFile: keep, atomically: true, encoding: .utf8) }
    let tail = lines.split(separator: "\n").filter { !$0.contains("typed") || $0.contains("typed x") || $0.contains("typed i") }.joined(separator: "\n")
    // It stays open while he types on (the query grows), with what was found.
    #expect(lines.contains("typed x text=\"Prep me for @fairwx\" picker=true"), "\(tail)")
    #expect(!lines.contains("mention: load \"Prep"), "the field never reloads what he typed: \(tail)")
    // (Where it stands is checked in thePickerInTheChatView: a headless window does not size its split view.)
    w.close()
  }

  @Test func mentionSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let demo = DemoBackend(wordDelay: 0)
    for (query, name) in [("fairw", "people"), ("", "suggest"), ("semester", "moment"), ("meeting:", "typed")] {
      let model = MentionPickerModel(backend: demo)
      model.debounce = 0
      model.update(query: query)
      await model.settle()
      model.move(1)
      for width in [340, 360] as [CGFloat] {
        for (scheme, look) in [(ColorScheme.light, "light"), (.dark, "dark")] {
          let view = VStack(alignment: .leading, spacing: 0) {
            MentionChips(types: model.types, lit: model.shownType, choose: { _ in }).padding(8)
            Divider()
            ForEach(Array(model.items.prefix(6).enumerated()), id: \.element.id) { i, item in MentionRow(item: item, selected: i == model.selected) }
          }
          .frame(width: width)
          .background(scheme == .dark ? Color(white: 0.17) : Color(white: 0.97))
          .environment(\.colorScheme, scheme)
          let r = ImageRenderer(content: view)
          r.scale = 2
          guard let image = r.cgImage else { continue }
          try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: "\(dir)/mention-\(name)-\(Int(width))-\(look).png"))
        }
      }
    }
  }
}

extension MentionLayoutTests {
  /// The composer's field is in the window and takes keys: what the demo's typing needs (before it, the keys go
  /// nowhere).
  /// The @ picker of the composer in [host]: what this window's picker answered and where it stands. Not the process's
  /// last (as it was), which the chat views of other suites' windows also wrote: they hear the demo typing too, and
  /// one that answered later wrote over this one's (run 48833976597: waited 60 s for "|fairw" that had come).
  static func picker(in host: NSView) -> MentionPickerModel? {
    (GraphPageTests.find(ComposerTextView.self, in: host)?.delegate as? ComposerField.Coordinator)?.parent.picker
  }

  static func composerReady(_ host: NSView) -> Bool {
    GraphPageTests.find(ComposerTextView.self, in: host).map { $0.window != nil && $0.isEditable } ?? false
  }
}

/// A composer at the bottom of a pane with the picker host over the pane, as the chat has them.
struct ComposerHarness: View {
  let picker: MentionPickerModel
  @State private var text = ""
  @State private var mentions: [Mention] = []
  @State private var files: [URL] = []
  @State private var reply: Message?
  @State private var spot = MentionSpot()
  @State private var control = ComposerControl()

  var body: some View {
    VStack {
      Spacer()
      Composer(text: $text, mentions: $mentions, files: $files, replyTo: $reply, readOnly: false, chatId: 1, picker: picker,
               control: control, spot: $spot, send: {}, editLast: { nil })
        .padding(.horizontal, 20).padding(.bottom, 14)
    }
    .mentionPicker(picker, spot: spot, control: control)
  }
}
