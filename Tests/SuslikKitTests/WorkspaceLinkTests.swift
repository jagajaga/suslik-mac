import Foundation
import Testing
@testable import SuslikKit

// feature: notes
/// Links to the assistant's workspace documents (CONTRACT: workspace documents, 2026-11-24): suslik://workspace/<path>
/// opens one; a note link the bot pointed into its workspace goes to the server as written, which answers with the
/// document. Every parser of suslik:// links knows both.
@Suite struct WorkspaceLinkTests {
  /// A note link into the workspace as older replies wrote it (it used to fail with "bad note path").
  static let olderReplyLink = "suslik://note/../../../home/node/.openclaw/workspace/research/supplier-intros-2030-05-14.md"
  static let olderReplyPath = "../../../home/node/.openclaw/workspace/research/supplier-intros-2030-05-14.md"

  @Test func olderReplyLinkOpensInEveryParser() throws {
    let url = try #require(URL(string: Self.olderReplyLink))
    #expect(SuslikLink(url) == .note(Self.olderReplyPath))
    #expect(SuslikLink(url)?.showTarget == "note:" + Self.olderReplyPath)
    #expect(DeepLink(url) == .note(path: Self.olderReplyPath))
    let source = try #require(SourceLink(url: url, title: "mutual connections report"))
    #expect(source.kind == .note && source.target == Self.olderReplyPath && source.showTarget == "note:" + Self.olderReplyPath)
    // In a reply's Markdown, as the chat draws it: the link keeps its "../".
    let s = Markdown.sources("Here is the [mutual connections report](\(Self.olderReplyLink)).")
    #expect(s.map(\.target) == [Self.olderReplyPath])
  }

  @Test func workspaceLinksInEveryParser() throws {
    let link = "suslik://workspace/research/supplier-intros-2030-05-14.md"
    let url = try #require(URL(string: link))
    #expect(SuslikLink(url) == .workspace("research/supplier-intros-2030-05-14.md"))
    #expect(SuslikLink(url)?.showTarget == "workspace:research/supplier-intros-2030-05-14.md")
    #expect(DeepLink(url) == .workspace(path: "research/supplier-intros-2030-05-14.md"))
    #expect(DeepLink(url)?.showTarget == "workspace:research/supplier-intros-2030-05-14.md")
    let source = try #require(SourceLink(url: url, title: ""))
    #expect(source.kind == .workspace && source.title == "supplier-intros-2030-05-14.md" && source.showTarget == "workspace:research/supplier-intros-2030-05-14.md")
    #expect(MentionRef.deepLink(ref: "workspace:research/a b.md") == "suslik://workspace/research/a%20b.md")
    #expect(SuslikLink(string: MentionRef.deepLink(ref: "workspace:research/a b.md")!) == .workspace("research/a b.md"))
    #expect(NoteTarget.workspace("research/x.md").showTarget == "workspace:research/x.md" && NoteTarget.vault("a.md").showTarget == "note:a.md")
  }

  /// Absolute and doubled-slash paths, encoded or not, reach the server as written.
  @Test func absolutePathsAreNotRefused() {
    for (link, path) in [("suslik://note//home/node/.openclaw/workspace/x.md", "/home/node/.openclaw/workspace/x.md"),
                         ("suslik://note/%2Fhome%2Fnode%2F.openclaw%2Fworkspace%2Fx.md", "/home/node/.openclaw/workspace/x.md"),
                         ("suslik://note/a/../../b", "a/../../b"), ("suslik://note/a\\b.md", "a\\b.md")] {
      #expect(SuslikLink(string: link) == .note(path), "\(link)")
      #expect(DeepLink(string: link) == .note(path: path), "\(link)")
      #expect(URL(string: link).flatMap { SourceLink(url: $0, title: "") }?.target == path, "\(link)")
    }
    for bad in ["suslik://note/", "suslik://note/%00", "suslik://workspace/"] {
      #expect(SuslikLink(string: bad) == nil, "\(bad)")
      #expect(DeepLink(string: bad) == nil, "\(bad)")
    }
    // Not percent-encoding: DeepLink reads the text and refuses it; URL(string:) repairs it ("%25zz"), so SuslikLink
    // reads it as the characters written.
    #expect(DeepLink(string: "suslik://workspace/%zz") == nil)
    #expect(SuslikLink(string: "suslik://workspace/%zz") == .workspace("%zz"))
  }

  @Test func percentEncodingRoundTrips() throws {
    for path in ["research/supplier intros.md", "research/c++ & notes #2 100%.md", "отчёты/Связи (ноябрь).md", "a/b?c=d.md", "../x/./y.md"] {
      let link = SuslikLink.workspaceURL(path)
      #expect(SuslikLink(string: link) == .workspace(path), "\(link)")
      #expect(DeepLink(string: link) == .workspace(path: path), "\(link)")
      #expect(DeepLink.workspace(path: path).url.absoluteString.hasPrefix("suslik://workspace/"))
      #expect(DeepLink(DeepLink.workspace(path: path).url) == .workspace(path: path), "\(path)")
      #expect(SuslikLink(string: SuslikLink.noteURL(path)) == .note(path), "\(path)")
    }
  }

  /// The path goes to the server as itself: "+", "&", "=" and "#" in a value are encoded, not read as a space or a
  /// new query item.
  @Test func queryValuesKeepTheirCharacters() throws {
    let q = GatewayClient.encodedQuery([URLQueryItem(name: "path", value: "../a/c++ & d=e #2 100%.md"), URLQueryItem(name: "x", value: "Я")])
    #expect(q == "path=../a/c%2B%2B%20%26%20d%3De%20%232%20100%25.md&x=%D0%AF")
    var comps = URLComponents(string: "https://example.com/api")!
    comps.percentEncodedQuery = q
    #expect(comps.queryItems?.first?.value == "../a/c++ & d=e #2 100%.md")
  }
}

@Suite struct WorkspaceDocumentTests {
  static let report = #"""
    {"source":"workspace","path":"research/supplier-intros-2030-05-14.md","name":"supplier-intros-2030-05-14.md","title":"supplier-intros-2030-05-14",
     "kind":"markdown","markdown":"# Mutual connections\n\nVia [[Marcus Fairweather]].","mtime":1795542528,"size":10527,
     "contentType":"text/markdown; charset=utf-8","links":{"Marcus Fairweather":"People/Marcus Fairweather.md"},
     "backlinks":[],"personId":null,"meetingId":null,"date":null,"aliases":[]}
    """#

  @Test func parsesAWorkspaceDocument() throws {
    let n = try Note.parse(Data(Self.report.utf8))
    #expect(n.source == .workspace && n.isWorkspace && n.kind == .markdown)
    #expect(n.name == "supplier-intros-2030-05-14.md" && n.title == "supplier-intros-2030-05-14" && n.size == 10527)
    #expect(n.contentType == "text/markdown; charset=utf-8" && n.mtime == 1795542528)
    #expect(n.target == .workspace("research/supplier-intros-2030-05-14.md"))
    #expect(n.backlinks.isEmpty && n.personId == nil && n.meetingId == nil)
    #expect(n.rendered.contains("[Marcus Fairweather](suslik://note/People/Marcus%20Fairweather.md)"))
  }

  @Test func parsesAFileAndANoteFromAnOlderServer() throws {
    let file = try Note.parse(Data(#"{"source":"workspace","path":"research/deck.pdf","name":"deck.pdf","title":"deck.pdf","kind":"file","markdown":"","mtime":1,"size":2400000,"contentType":"application/pdf","links":{},"backlinks":[]}"#.utf8))
    #expect(file.kind == .file && file.size == 2_400_000 && file.title == "deck.pdf" && file.isWorkspace)
    let text = try Note.parse(Data(#"{"source":"workspace","path":"t.txt","name":"t.txt","title":"t.txt","kind":"text","markdown":"```\nx\n```"}"#.utf8))
    #expect(text.kind == .text && text.markdown == "```\nx\n```")
    let old = try Note.parse(Data(#"{"path":"People/Marcus Fairweather.md","title":"Marcus Fairweather","markdown":"x","mtime":5}"#.utf8))
    #expect(old.source == .vault && !old.isWorkspace && old.kind == .markdown && old.name == "Marcus Fairweather.md" && old.size == nil)
    #expect(old.target == .vault("People/Marcus Fairweather.md"))
    let vault = try Note.parse(Data(#"{"source":"vault","path":"a.md","markdown":""}"#.utf8))
    #expect(vault.source == .vault && vault.title == "a")
  }

  func error(_ status: Int, _ body: [String: Any]) -> GatewayError {
    GatewayError(status: status, message: body["error"] as? String ?? "HTTP \(status)", body: try? JSONSerialization.data(withJSONObject: body))
  }

  @Test func mapsTheErrors() {
    let gone = error(404, ["error": "This file is no longer in the assistant's workspace.", "code": "file_gone"])
    #expect(NoteFailure.of(gone, target: .workspace("research/supplier-intros-2030-05-14.md")) == .fileGone(name: "supplier-intros-2030-05-14.md"))
    #expect(NoteFailure.of(gone, target: .vault(WorkspaceLinkTests.olderReplyPath)) == .fileGone(name: "supplier-intros-2030-05-14.md"))
    let notSetUp = error(404, ["error": "workspace is not set up on this server"])
    #expect(NoteFailure.of(notSetUp, target: .workspace("x.md")) == .workspaceUnavailable)
    #expect(NoteFailure.of(notSetUp, target: .vault("../x.md")) == .workspaceUnavailable)
    // An older server: no such route.
    #expect(NoteFailure.of(GatewayError(status: 404, message: "HTTP 404"), target: .workspace("x.md")) == .workspaceUnavailable)
    // As today: a vault note that is not there, a path refused, the owner only.
    #expect(NoteFailure.of(error(404, ["error": "no such note"]), target: .vault("a.md")) == .other)
    #expect(NoteFailure.of(error(400, ["error": "bad note path", "code": "bad_path"]), target: .vault("../../etc/passwd")) == .other)
    #expect(NoteFailure.of(error(403, ["error": "owner only"]), target: .workspace("x.md")) == .other)
    #expect(NoteFailure.of(CocoaError(.fileNoSuchFile), target: .workspace("x.md")) == .other)
  }

  /// The demo answers as the gateway does: a document by its workspace path or by the bot's broken note link, a file's
  /// bytes, a document that is gone, and a path that is neither.
  @Test func theDemoServesTheWorkspace() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let report = try await demo.note(.workspace("research/supplier-intros-2030-05-14.md"))
    #expect(report.isWorkspace && report.kind == .markdown && report.title == "supplier-intros-2030-05-14" && report.markdown.contains("Mutual connections"))
    let viaNote = try await demo.note(.vault(WorkspaceLinkTests.olderReplyPath))
    #expect(viaNote == report)
    let absolute = try await demo.note(.vault("/home/node/.openclaw/workspace/research/supplier-intros-2030-05-14.md"))
    #expect(absolute == report)
    let deck = try await demo.note(.workspace("research/price-sheet.pdf"))
    #expect(deck.kind == .file && deck.markdown.isEmpty && deck.size.map { $0 > 0 } == true)
    let bytes = try await demo.workspaceFile(path: deck.path)
    #expect(bytes.count == deck.size && bytes.starts(with: Data("%PDF".utf8)))
    await #expect(throws: GatewayError.self) { try await demo.note(.workspace("research/supplier-intros-2030-05-07.md")) }
    do { _ = try await demo.note(.workspace("research/supplier-intros-2030-05-07.md")) } catch {
      #expect(NoteFailure.of(error, target: .workspace("research/supplier-intros-2030-05-07.md")) == .fileGone(name: "supplier-intros-2030-05-07.md"))
    }
    do { _ = try await demo.note(.vault("../../../etc/passwd")); Issue.record("not refused") } catch {
      #expect((error as? GatewayError)?.status == 400)
    }
    let vault = try await demo.note(.vault("Projects/Notes on item 1.md"))
    #expect(vault.source == .vault)
    // The demo chat's reply holds both link forms.
    let reply = try await demo.messages(chatId: 109, before: nil, limit: 10).messages.last { $0.fromBot }
    let links = Markdown.sources(reply?.text ?? "").map(\.showTarget)
    #expect(links.contains("workspace:research/supplier-intros-2030-05-14.md") && links.contains("note:" + WorkspaceLinkTests.olderReplyPath))
  }
}
