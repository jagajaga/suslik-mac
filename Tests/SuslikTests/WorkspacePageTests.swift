import AppKit
import SwiftUI
import Testing
@testable import Suslik
@testable import SuslikKit

// feature: notes
/// The note page with documents of the assistant's workspace: what it shows of one, where its links lead, and how it
/// looks (offscreen, as PageSnapshotTests).
@MainActor @Suite struct WorkspacePageTests {
  func sections() async -> Sections {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    await store.refresh()
    return Sections(store: store)
  }

  /// A workspace document has the label and its text (or its file), never the vault's chips or "Linked from", whatever
  /// the server sends with it; a vault note keeps them.
  @Test func aWorkspaceDocumentHasNoneOfTheVaultsParts() {
    let back = [NoteRow(path: "People/Marcus Fairweather.md")]
    var n = Note(path: "research/r.md", title: "r", mtime: 1, markdown: "x", backlinks: back, personId: "p_marcus", meetingId: "rec_1", source: .workspace)
    #expect(NotePage.parts(n) == [.workspaceLabel, .body])
    n.kind = .file
    #expect(NotePage.parts(n) == [.workspaceLabel, .file])
    n.kind = .text
    #expect(NotePage.parts(n) == [.workspaceLabel, .body])
    n.source = .vault; n.kind = .markdown
    #expect(NotePage.parts(n) == [.meta, .chips, .body, .backlinks])
    #expect(NotePage.parts(Note(path: "a.md", title: "a", mtime: 0, markdown: "")) == [.meta, .body])
  }

  @Test func linksOpenTheDocumentOnTheNotePage() async {
    let s = await sections()
    #expect(s.show("workspace:research/supplier-intros-2030-05-14.md") == .notes)
    #expect(s.noteTarget == .workspace("research/supplier-intros-2030-05-14.md") && s.notePath == nil)
    // The older-reply link: the path as written, for the server to read.
    #expect(s.show("note:" + WorkspaceLinkTestPaths.olderReplyPath) == .notes)
    #expect(s.noteTarget == .vault(WorkspaceLinkTestPaths.olderReplyPath))
    // From a link on the page: Back returns to the document.
    s.openNote(.workspace("research/supplier-intros-2030-05-14.md"), fromLink: false)
    s.openNote(.vault("People/Marcus Fairweather.md"), fromLink: true)
    #expect(s.noteBack == [.workspace("research/supplier-intros-2030-05-14.md")] && s.notePath == "People/Marcus Fairweather.md")
    // Recent is the vault's: a workspace document is not added to it.
    let before = s.recent
    s.noteOpened(Note(path: "research/r.md", title: "r", mtime: 1, markdown: "", source: .workspace))
    #expect(s.recent == before)
  }

  /// The report's text is drawn under the label at every width (not only the title), and a gone file says so.
  @Test func theReportAndTheGoneFileAreDrawn() async throws {
    let s = await sections()
    for width in [480, 1220] as [CGFloat] {
      let page = NotePage(sections: s, target: .workspace("research/supplier-intros-2030-05-14.md")).environment(s)
      let rep = try #require(await Offscreen.draw(page, size: NSSize(width: width, height: 640)))
      let label = Offscreen.ink(rep, in: CGRect(x: 32, y: 74, width: 150, height: 18))
      let body = Offscreen.ink(rep, in: CGRect(x: 32, y: 100, width: min(width, 780) - 64, height: 150))
      #expect(label > 0.02 && body > 0.01, "width \(width): label \(label), body \(body)")
    }
    let gone = NotePage(sections: s, target: .workspace("research/supplier-intros-2030-05-07.md")).environment(s)
    let rep = try #require(await Offscreen.draw(gone, size: NSSize(width: 672, height: 480)))
    #expect(Offscreen.ink(rep, in: CGRect(x: 100, y: 0, width: 472, height: 480)) > 0.005)
  }

  /// `SUSLIK_SNAPSHOTS=DIR swift test --filter workspaceSnapshots`: the report at two widths, light and dark; the same
  /// report from the older-reply link; a file; a gone file; a vault note beside them to compare.
  @Test func workspaceSnapshots() async throws {
    guard let dir = ProcessInfo.processInfo.environment["SUSLIK_SNAPSHOTS"] else { return }
    try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
    let s = await sections()
    for (look, name) in [(NSAppearance.Name.aqua, "light"), (.darkAqua, "dark")] {
      for width in [560, 1220] as [CGFloat] {
        let page = NotePage(sections: s, target: .workspace("research/supplier-intros-2030-05-14.md")).environment(s)
        try Offscreen.write(await Offscreen.draw(page, size: NSSize(width: width, height: 760), look: look), "\(dir)/workspace-report-\(Int(width))-\(name).png")
        let vault = NotePage(sections: s, path: "People/Marcus Fairweather.md").environment(s)
        try Offscreen.write(await Offscreen.draw(vault, size: NSSize(width: width, height: 760), look: look, settle: 1), "\(dir)/vault-note-\(Int(width))-\(name).png")
      }
      let viaOlderReply = NotePage(sections: s, target: .vault(WorkspaceLinkTestPaths.olderReplyPath)).environment(s)
      try Offscreen.write(await Offscreen.draw(viaOlderReply, size: NSSize(width: 672, height: 520), look: look), "\(dir)/workspace-older-reply-672-\(name).png")
      for width in [420, 672] as [CGFloat] {
        let file = NotePage(sections: s, target: .workspace("research/price-sheet.pdf")).environment(s)
        try Offscreen.write(await Offscreen.draw(file, size: NSSize(width: width, height: 300), look: look), "\(dir)/workspace-file-\(Int(width))-\(name).png")
      }
      let gone = NotePage(sections: s, target: .workspace("research/supplier-intros-2030-05-07.md")).environment(s)
      try Offscreen.write(await Offscreen.draw(gone, size: NSSize(width: 672, height: 420), look: look), "\(dir)/workspace-gone-672-\(name).png")
    }
  }
}

enum WorkspaceLinkTestPaths {
  /// The older-reply note link into the workspace, decoded.
  static let olderReplyPath = "../../../home/node/.openclaw/workspace/research/supplier-intros-2030-05-14.md"
}
