import AppKit
import SwiftUI
import Testing
import WebKit
@testable import Suslik
@testable import SuslikKit
@testable import SuslikUI

/// Hands out a widget's document as the gateway has it now, and counts how often it was asked.
private actor WidgetFixture: WidgetBackend {
  var document: String?
  var asked = 0
  init(_ document: String?) { self.document = document }
  func serve(_ d: String?) { document = d }
  func widgetDocument(chatId: Int64, widgetId: String) async throws -> String {
    asked += 1
    guard let document else { throw GatewayError(status: 502, message: "No answer") }
    return document
  }
}

/// A widget whose data changed (a new sha256) shows its new document without a restart, and never under his hand.
// feature: chat.widgets
@MainActor @Suite(.serialized) struct WidgetPageTests {
  /// Every test its own widget: the documents are kept for the whole app.
  private let id = "w_\(UUID().uuidString)"
  private func info(_ sha: String, id: String? = nil) -> WidgetInfo { WidgetInfo(widget(sha, id: id))! }
  private func widget(_ sha: String, id: String? = nil) -> JSONValue {
    .object(["id": .string(id ?? self.id), "title": .string("Tide table"), "height": .number(400), "sha256": .string(sha)])
  }

  /// Is the card on screen (what the web view says in the app)?
  @MainActor private final class Screen { var on = true }

  private func opened(_ backend: WidgetFixture, on screen: Screen) async -> WidgetPage {
    let page = WidgetPage(height: 300, look: .milliseconds(5))
    page.onScreen = { screen.on }
    page.show(info("a"), chatId: 1, backend: backend)
    await until("the first document") { page.html != nil }
    return page
  }

  @Test func documentsAreKeptByIdAndShaTheNewestOnly() async throws {
    let backend = WidgetFixture("old")
    let docs = WidgetDocuments.shared
    #expect(try await docs.html(info("a"), chatId: 1, backend: backend) == "old")
    await backend.serve("new")
    #expect(try await docs.html(info("a"), chatId: 1, backend: backend) == "old", "the same document is not fetched again")
    #expect(await backend.asked == 1)
    #expect(try await docs.html(info("b"), chatId: 1, backend: backend) == "new")
    #expect(try await docs.html(info("b", id: id + "2"), chatId: 1, backend: backend) == "new")
    #expect(await backend.asked == 3, "another widget has its own")
    // The old one was dropped: asking for it fetches.
    _ = try await docs.html(info("a"), chatId: 1, backend: backend)
    #expect(await backend.asked == 4)
  }

  @Test func aNewShaShowsTheNewDocument() async {
    let backend = WidgetFixture("old")
    let page = await opened(backend, on: Screen())
    #expect(page.html == "old")
    await backend.serve("new")
    page.show(info("a"), chatId: 1, backend: backend)
    page.show(info("b"), chatId: 1, backend: backend)
    await until("the new document") { page.html == "new" }
    #expect(await backend.asked == 2)
  }

  @Test func aTouchedPageStaysUntilItIsOffScreen() async {
    let backend = WidgetFixture("old"), screen = Screen()
    let page = await opened(backend, on: screen)
    page.touched = true
    await backend.serve("new")
    page.show(info("b"), chatId: 1, backend: backend)
    await until("the new document fetched") { await backend.asked == 2 }
    await never("a swap under his hand", within: .milliseconds(150)) { page.html != "old" }
    screen.on = false
    await until("the new document") { page.html == "new" }
    #expect(!page.touched, "the new page is untouched")
  }

  @Test func theNewestDocumentIsTheOneThatWaited() async {
    let backend = WidgetFixture("old"), screen = Screen()
    let page = await opened(backend, on: screen)
    page.touched = true
    for (sha, html) in [("b", "newer"), ("c", "newest")] {
      let before = await backend.asked
      await backend.serve(html)
      page.show(info(sha), chatId: 1, backend: backend)
      await until("\(html) fetched") { await backend.asked == before + 1 }
    }
    await never("a swap under his hand", within: .milliseconds(100)) { page.html != "old" }
    screen.on = false
    await until("the newest document") { page.html == "newest" }
  }

  @Test func aFailedFetchKeepsTheOldDocument() async {
    let backend = WidgetFixture("old"), screen = Screen()
    let page = await opened(backend, on: screen)
    await backend.serve(nil)
    page.show(info("b"), chatId: 1, backend: backend)
    await until("the failed fetch") { await backend.asked == 2 }
    await never("anything but the old page", within: .milliseconds(100)) { page.html != "old" || page.failed != nil }
    // The card comes back on screen: asked again.
    await backend.serve("new")
    page.show(info("b"), chatId: 1, backend: backend)
    await until("the new document") { page.html == "new" }
  }

  @Test func withNothingToShowItSaysWhyAndTriesAgain() async {
    let backend = WidgetFixture(nil)
    let page = WidgetPage(height: 300)
    page.show(info("a"), chatId: 1, backend: backend)
    await until("the reason") { page.failed != nil }
    await backend.serve("new")
    page.show(info("a"), chatId: 1, backend: backend)
    await until("the document") { page.html == "new" && page.failed == nil }
  }

  /// A page put in while he looks keeps the card as tall as it was; the chat around it does not move.
  @Test func theCardKeepsItsHeightWhileHeLooks() async {
    let backend = WidgetFixture("old"), screen = Screen()
    let page = await opened(backend, on: screen)
    page.asks(height: 200)
    #expect(page.height == 200, "the first page has its own height at once")
    await backend.serve("new")
    page.show(info("b"), chatId: 1, backend: backend)
    await until("the new document") { page.html == "new" }
    page.asks(height: 350)
    await never("a jump", within: .milliseconds(100)) { page.height != 200 }
    screen.on = false
    await until("the new page's height, off screen") { page.height == 350 }

    screen.on = true
    await backend.serve("third")
    page.show(info("c"), chatId: 1, backend: backend)
    await until("the third document") { page.html == "third" }
    page.touched = true
    page.asks(height: 260)
    #expect(page.height == 260, "he opened something in it: the card follows")
  }

  /// The large view goes by its message in the chat, not by the widget it was opened with.
  @Test func theLargeViewFollowsTheMessage() {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    let view = WidgetFullView(info: info("a"), chatId: 7, store: store)
    #expect(view.now.sha256 == "a")
    var m = Message(id: 5, chatId: 7, role: "assistant", text: "Tides", date: 1)
    m.widget = widget("b")
    store.messages[7] = []
    store.apply(.message(m))
    #expect(view.now.sha256 == "b")
  }

  /// The real web view: the new document goes in it with what the widget had saved, and the page tells of his hand.
  @Test func theWebViewTakesTheNewDocumentAndKeepsWhatWasSaved() async throws {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    let page = WidgetPage(height: 300)
    func view(_ name: String) -> WidgetWebView {
      WidgetWebView(info: info(name), chatId: 1, store: store, page: page, html: "<p id=n>\(name)</p><div style='height:180px'></div>")
    }
    let host = NSHostingView(rootView: view("old"))
    host.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
    let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
    window.contentView = host
    host.layoutSubtreeIfNeeded()
    func find(_ v: NSView) -> WKWebView? { v as? WKWebView ?? v.subviews.lazy.compactMap(find).first }
    let web = try #require(find(host))
    func js(_ s: String) async -> String? { (try? await web.evaluateJavaScript(s)) as? String }
    let name = "document.getElementById('n')?.textContent"

    try await untilOrStop("the old page") { await js(name) == "old" }
    _ = await js("suslik.save('port','Golvik');''")
    try await untilOrStop("the saved value") { WidgetDocuments.shared.state.values(id)["port"] != nil }
    /// [event] in the page, and whether the app then took the page for one he uses (a saved value says it was told).
    func uses(_ event: String) async throws -> Bool {
      page.touched = false
      let mark = UUID().uuidString
      _ = await js("document.getElementById('n').dispatchEvent(new \(event));suslik.save('mark','\(mark)');''")
      try await untilOrStop("the page's word") { WidgetDocuments.shared.state.values(id)["mark"] == mark }
      return page.touched
    }
    #expect(try await !uses("Event('scroll')"), "the page scrolled by itself")
    // What an iPhone's page gets when he scrolls the chat with his finger on the card (seen in the simulator).
    for event in ["PointerEvent('pointerdown',{pointerType:'touch',bubbles:true})", "PointerEvent('pointermove',{pointerType:'touch',buttons:1,bubbles:true})",
                  "Event('touchmove',{bubbles:true,cancelable:true})", "PointerEvent('pointerup',{pointerType:'touch',bubbles:true})"] {
      #expect(try await !uses(event), "\(event)")
    }
    #expect(try await uses("Event('scroll')"), "his scrolling in the page")

    host.rootView = view("new")
    try await untilOrStop("the new page") { await js(name) == "new" }
    #expect(find(host) === web, "the same web view: no blank card in between")
    #expect(await js("suslik.load('port')") == "Golvik")

    // Every new page tells anew.
    for (n, event) in ["PointerEvent('pointerdown',{pointerType:'mouse',bubbles:true})", "Event('click')", "Event('input')", "Event('keydown')",
                       // A drag the page handles: by its style, or by cancelling the touch.
                       "PointerEvent('pointerdown',{pointerType:'touch',bubbles:true})", "Event('touchmove',{bubbles:true,cancelable:true})"].enumerated() {
      host.rootView = view("page \(n)")
      try await untilOrStop("page \(n)") { await js(name) == "page \(n)" }
      if n == 4 { _ = await js("document.getElementById('n').style.touchAction='none';''") }
      if n == 5 { _ = await js("document.addEventListener('touchmove',function(e){e.preventDefault()},{passive:false});''") }
      #expect(try await uses(event), "\(event)")
    }
  }

  /// The message comes again with the new widget: its row in the Mac's chat takes it, in place.
  @Test func aRowInTheChatTakesTheNewDocument() async throws {
    let h = ChatListTests.Harness()
    let backend = WidgetFixture(nil)
    /// Kept as if fetched: the row asks the demo's backend, which has no such widget.
    func message(_ sha: String) async throws -> Message {
      await backend.serve("<p id=n>\(sha)</p>")
      _ = try await WidgetDocuments.shared.html(info(sha), chatId: 1, backend: backend)
      var m = Message(id: 5, chatId: 1, role: "assistant", text: "Tides", date: 1_800_000_000)
      m.widget = widget(sha)
      return m
    }
    func find(_ v: NSView) -> WKWebView? { v as? WKWebView ?? v.subviews.lazy.compactMap(find).first }
    func shows(_ sha: String) async -> Bool {
      guard let web = find(h.list.container) else { return false }
      return (try? await web.evaluateJavaScript("document.getElementById('n').textContent")) as? String == sha
    }
    await h.show([try await message("a")])
    try await untilOrStop("the widget in its row") { await shows("a") }
    let web = find(h.list.container)
    await h.show([try await message("b")])
    try await untilOrStop("the new document in its row") { await shows("b") }
    #expect(find(h.list.container) === web)
    #expect(web?.isOnScreen == false, "a window that is not shown")

    // The same row, used again for another message's widget, starts afresh.
    var other = Message(id: 6, chatId: 1, role: "assistant", text: "Tides", date: 1_800_000_000)
    other.widget = widget("a", id: id + "3")
    await backend.serve("<p id=n>other</p>")
    _ = try await WidgetDocuments.shared.html(info("a", id: id + "3"), chatId: 1, backend: backend)
    await h.show([other])
    try await untilOrStop("the other widget") { await shows("other") }
    #expect(find(h.list.container) !== web)
  }
}
