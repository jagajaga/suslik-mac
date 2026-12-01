import Foundation
import Testing
@testable import SuslikKit

@Suite struct TableTests {
  @Test func parsesAPipeTable() {
    let md = "Budget:\n\n| Item | Cost |\n|:--|--:|\n| Salaries | €18,000 |\n| A \\| B | 3 |\n\nAfter."
    let b = Markdown.blocks(md)
    #expect(b == [.paragraph("Budget:"),
                  .table(MarkdownTable(header: ["Item", "Cost"], rows: [["Salaries", "€18,000"], ["A | B", "3"]], alignments: [.left, .right])),
                  .paragraph("After.")])
  }

  @Test func tableWithoutOuterPipesAndRaggedRows() {
    let b = Markdown.blocks("a | b | c\n--- | :-: | ---\n1 | 2\n4 | 5 | 6 | 7")
    guard case .table(let t)? = b.first else { Issue.record("no table: \(b)"); return }
    #expect(t.alignments == [.none, .center, .none])
    #expect(t.rows == [["1", "2", ""], ["4", "5", "6"]])
  }

  @Test func pipesWithoutDelimiterStayText() {
    #expect(Markdown.blocks("a | b\nnot a rule") == [.paragraph("a | b\nnot a rule")])
    #expect(Markdown.blocks("| a | b |\n|---|") == [.paragraph("| a | b |\n|---|")])
  }

  @Test func copiesAsMarkdownAndText() {
    let t = MarkdownTable(header: ["Item", "**Cost**"], rows: [["x|y", "1"]], alignments: [.none, .right])
    #expect(t.markdown == "| Item | **Cost** |\n| --- | ---: |\n| x\\|y | 1 |")
    #expect(t.tsv == "Item\tCost\nx|y\t1")
    // What Copy as Markdown gives parses back to the same table.
    #expect(Markdown.blocks(t.markdown) == [.table(t)])
  }

  @Test func codeFenceWithPipesIsCode() {
    #expect(Markdown.blocks("```\na | b\n--|--\n```") == [.code(language: "", text: "a | b\n--|--")])
  }
}

@Suite struct SourceTests {
  @Test func findsSourcesInOrderOnce() {
    let text = "From [the call](suslik://meeting/rec_1), [Marcus](suslik://person/p_d), [notes](suslik://note/People/Marcus%20S), "
      + "[mail](suslik://inbox/m7), [again](suslik://meeting/rec_1), [a chat](suslik://chat/5) and [web](https://x.org)."
    let s = Markdown.sources(text)
    #expect(s.map(\.kind) == [.meeting, .person, .note, .inbox])
    #expect(s.map(\.title) == ["the call", "Marcus", "notes", "mail"])
    #expect(s[2].target == "People/Marcus S")
    #expect(s[2].showTarget == "note:People/Marcus S" && s[3].showTarget == "inbox:m7" && s[0].showTarget == nil)
  }

  @Test func speechSkipsCodeAndReadsTables() {
    let s = Markdown.speechText("## Plan\n\n- **one**\n\n```\nx\n```\n\n| A | B |\n|---|---|\n| 1 | 2 |\n\nSee [site](https://a.b/c).")
    #expect(s == "Plan.\n\none.\n\nCode block skipped.\n\nA, B.\n\n1, 2.\n\nSee site.")
  }
}

@Suite struct FinishedRunTests {
  func activity(_ mid: Int64?, done: Bool = true) -> Activity {
    var a = Activity(chatId: 3, runId: "r\(mid ?? 0)", phase: done ? "done" : "working", active: !done, startedAt: 1_000,
                     steps: [ActivityStep(id: "1", kind: "memory", label: "Searching", summary: nil, status: "done")])
    a.messageId = mid
    a.thoughtMs = 23_400
    return a
  }

  @Test func wording() {
    #expect(FinishedRun.duration(ms: 400) == "1 s")
    #expect(FinishedRun.duration(ms: 23_400) == "23 s")
    #expect(FinishedRun.duration(ms: 65_000) == "1 min 5 s")
    #expect(FinishedRun.duration(ms: 120_000) == "2 min")
    #expect(FinishedRun.duration(ms: 725_000) == "12 min")
    #expect(FinishedRun(activity(9))?.thoughtFor == "Thought for 23 s")
  }

  @Test func onlyFinishedRunsWithAReplyAndSteps() {
    #expect(FinishedRun(activity(9)) != nil)
    #expect(FinishedRun(activity(9, done: false)) == nil)
    #expect(FinishedRun(activity(nil)) == nil)
    var empty = activity(9); empty.steps = []
    #expect(FinishedRun(empty) == nil)
  }

  @Test func keptOnDiskNewestThreeHundred() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("runs-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let runs = FinishedRuns(url: url)
    for i in 1...305 { runs.add(FinishedRun(activity(Int64(i)))!) }
    #expect(!runs.add(FinishedRun(activity(305))!))
    let again = FinishedRuns(url: url)
    #expect(again.count == FinishedRuns.keep)
    #expect(again.run(chatId: 3, messageId: 5) == nil)
    #expect(again.run(chatId: 3, messageId: 6)?.steps.count == 1)
    again.forget(chatId: 3)
    #expect(FinishedRuns(url: url).count == 0)
  }

  @MainActor @Test func storeKeepsTheStepsOfAFinishedTurn() {
    let store = Store(session: Session(server: "demo", token: "t", ownerName: "", botName: ""), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    var live = activity(9, done: false); live.messageId = nil
    store.apply(.activity(live))
    #expect(store.isThinking(3))
    store.apply(.activity(activity(9)))
    #expect(!store.isThinking(3))
    #expect(store.finishedRun(chatId: 3, messageId: 9)?.thoughtMs == 23_400)
    store.apply(.chatDeleted(3))
    #expect(store.finishedRun(chatId: 3, messageId: 9) == nil)
  }

  /// A turn held from before a reconnect is not at work any more unless the server says so after its hello.
  @MainActor @Test func reconnectDropsATurnTheServerNoLongerHas() {
    let store = Store(session: Session(server: "demo", token: "t", ownerName: "", botName: ""), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    var stale = activity(9, done: false); stale.messageId = nil
    store.apply(.activity(stale))
    store.apply(.typing(chatId: 3, active: true))
    #expect(store.isThinking(3))
    store.apply(.hello(connected: true))
    #expect(!store.isThinking(3))
    #expect(store.activities[3] == nil)
    #expect(!store.typing.contains(3))
    // The server's replay after the hello brings a turn really at work back.
    store.apply(.activity(stale))
    #expect(store.isThinking(3))
  }
}

@Suite struct WidgetPolicyTests {
  let id = "w_split"

  @Test func decodesTheMessageWidget() {
    let w = WidgetInfo(.object(["id": .string("w1"), "title": .string("Sudoku"), "height": .number(5000)]))
    #expect(w?.title == "Sudoku" && w?.inlineHeight == 1200)
    #expect(WidgetInfo(.object(["title": .string("x")])) == nil)
    #expect(WidgetInfo(nil) == nil)
  }

  @Test func documentAddressIsAHashedHostOfItsOwn() {
    let u = WidgetPolicy.documentURL(id)
    #expect(u.scheme == "suslik-widget" && u.host?.count == 33 && u.host?.hasPrefix("w") == true)
    #expect(WidgetPolicy.documentURL("other") != u)
  }

  @Test func navigation() {
    let doc = WidgetPolicy.documentURL(id)
    #expect(WidgetPolicy.navigation(doc, widgetId: id, mainFrame: true, userClicked: false) == .stay)
    #expect(WidgetPolicy.navigation(URL(string: doc.absoluteString + "#x"), widgetId: id, mainFrame: true, userClicked: false) == .stay)
    #expect(WidgetPolicy.navigation(doc, widgetId: id, mainFrame: false, userClicked: false) == .deny)
    let web = URL(string: "https://example.com/a")!
    #expect(WidgetPolicy.navigation(web, widgetId: id, mainFrame: true, userClicked: true) == .askToOpen(web))
    #expect(WidgetPolicy.navigation(web, widgetId: id, mainFrame: true, userClicked: false) == .deny)
    #expect(WidgetPolicy.navigation(web, widgetId: id, mainFrame: false, userClicked: true) == .deny)
    for bad in ["file:///etc/passwd", "javascript:alert(1)", "data:text/html,hi", "https://user:pw@bank.com/", "suslik://chat/1"] {
      #expect(WidgetPolicy.navigation(URL(string: bad), widgetId: id, mainFrame: true, userClicked: true) == .deny, "\(bad)")
    }
  }

  @Test func sendText() {
    #expect(WidgetPolicy.sendText("  hi \n") == "hi")
    #expect(WidgetPolicy.sendText("   ") == nil)
    #expect(WidgetPolicy.sendText(String(repeating: "a", count: 1001)) == nil)
  }

  @Test func composeHeadsTheBotsDocument() {
    let page = WidgetPolicy.compose("<!DOCTYPE html><html><link rel=dns-prefetch href=//x.y><template shadowrootmode=open>",
                                    themeCSS: "a{}</style>", dark: true, saved: ["k": "</script>"])
    #expect(page.hasPrefix("<!DOCTYPE html><meta charset=\"utf-8\">"))
    let bots = page.components(separatedBy: "</script>").last ?? ""
    #expect(!bots.contains("<link") && bots.contains("<x-link") && !bots.contains("shadowrootmode"))
    #expect(!page.contains("a{}</style>") && !page.contains("\"</script>\""))
    #expect(page.contains("theme:'dark'") && page.contains("RTCPeerConnection"))
    #expect(DemoFiles.data("demo-voice").starts(with: Array("OggS".utf8)))
    #expect(WidgetPolicy.compose("<p>hi", themeCSS: "", dark: false, saved: [:]).hasPrefix("<!doctype html><meta"))
  }

  @Test func cspClosesTheNetwork() {
    for d in ["default-src 'none'", "connect-src 'none'", "frame-src 'none'", "form-action 'none'", "sandbox allow-scripts allow-forms"] {
      #expect(WidgetPolicy.csp.contains(d))
    }
    #expect(!WidgetPolicy.csp.contains("allow-same-origin"))
    #expect(WidgetPolicy.permissions.contains("microphone=()") && WidgetPolicy.permissions.contains("camera=()"))
  }

  @Test func stateIsKeptPerWidgetWithALimit() {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("widgets-\(UUID().uuidString).json")
    defer { try? FileManager.default.removeItem(at: url) }
    let s = WidgetState(url: url)
    #expect(s.save("a", key: "split", value: "{\"s\":18}"))
    #expect(s.save("b", key: "split", value: "other"))
    #expect(!s.save("a", key: "big", value: String(repeating: "x", count: WidgetState.maxBytes)))
    let again = WidgetState(url: url)
    #expect(again.values("a") == ["split": "{\"s\":18}"] && again.values("b") == ["split": "other"])
    again.save("a", key: "split", value: nil)
    #expect(WidgetState(url: url).values("a").isEmpty)
  }
}

@Suite struct UploadLimitTests {
  @Test func readsTheServersLimit() {
    #expect(Store.limit(from: "File is larger than 4096 MB") == 4096 << 20)
    #expect(Store.limit(from: "File is larger than 2 GB") == 2 << 30)
    #expect(Store.limit(from: "Too large") == nil)
    #expect(Store.tooMany(3) == "3 files didn't fit: a message holds up to 20. Resend to send them as the next one")
  }

  @MainActor @Test func moreThanTwentyFilesWaitForResend() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("up-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    let files = try (1...23).map { i -> URL in
      let u = dir.appendingPathComponent("f\(i).txt"); try Data("\(i)".utf8).write(to: u); return u
    }
    let outbox = Outbox(url: nil)
    let store = Store(session: Session(server: "demo", token: "t", ownerName: "", botName: ""), backend: DemoBackend(wordDelay: 0), outbox: outbox)
    store.send(chatId: 101, text: "files", files: files)
    let waiting = outbox.pending(chatId: 101)
    #expect(waiting.count == 2)
    #expect(waiting[0].uploads?.count == 20 && waiting[1].uploads?.count == 3)
    #expect(waiting[1].failed?.hasPrefix("3 files didn't fit") == true)
    #expect(waiting[1].localMessage.attachments.count == 3 && waiting[1].localMessage.delivery == "failed")
    await store.flushOutbox()
    #expect(outbox.pending(chatId: 101).count == 1)
    let sent = store.messages[101]?.last
    #expect(sent?.text == "files" && sent?.attachments.count == 20)
    store.retry(clientId: waiting[1].clientId)
    await store.flushOutbox()
    #expect(outbox.pending(chatId: 101).isEmpty)
  }
}

@Suite struct FileMetaTests {
  @Test func picturesSendTheirSize() throws {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("plan-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: url) }
    try DemoFiles.plan().write(to: url)
    #expect(FileMeta.of(url, mimeType: "image/png") == FileMeta(width: 900, height: 1400, duration: 0))
  }
}
