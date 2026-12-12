import Foundation
import Testing
@testable import SuslikKit

/// What the composer holds goes as ONE message: the text and every file put in it (pasted, dropped, picked, shared in),
/// so the bot gets one turn with the text and the media (owner: "images or anything I paste or add: send as a part of
/// messages, plus text, not separately"). Mac and iPhone both send through Store.send.
@MainActor @Suite struct OneMessageSendTests {
  func store() -> Store {
    Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
  }

  func files(_ names: [String]) throws -> [URL] {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("one-message-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return try names.enumerated().map { i, n in
      let u = dir.appendingPathComponent(n)
      try Data(repeating: UInt8(i + 1), count: 100 + i).write(to: u)
      return u
    }
  }

  /// His messages the server has in chat 101, after the ones there before.
  func sent(_ s: Store, after before: Int) -> [Message] {
    Array((s.messages[101] ?? []).filter { $0.role == "user" && $0.id > 0 }.dropFirst(before))
  }

  func mine(_ s: Store) -> Int { (s.messages[101] ?? []).filter { $0.role == "user" && $0.id > 0 }.count }

  @Test func textAndSeveralFilesAreOneMessage() async throws {
    let s = store()
    await s.refresh(); await s.open(101)
    let before = mine(s)
    let picked = try files(["Pasted Image.png", "photo.jpg", "report.pdf"])
    s.send(chatId: 101, text: "what is in these?", files: picked)
    await until("the message is sent") { s.outbox.pending(chatId: 101).isEmpty && mine(s) > before }
    try? await Task.sleep(for: .milliseconds(200))
    let out = sent(s, after: before)
    #expect(out.count == 1, "one message, not the text and the files apart")
    #expect(out.first?.text == "what is in these?")
    #expect(out.first?.attachments.map(\.name) == ["Pasted Image.png", "photo.jpg", "report.pdf"])
  }

  @Test func picturesWithoutTextAreOneMessage() async throws {
    let s = store()
    await s.refresh(); await s.open(101)
    let before = mine(s)
    s.send(chatId: 101, text: "", files: try files(["a.png", "b.png"]))
    await until("the message is sent") { s.outbox.pending(chatId: 101).isEmpty && mine(s) > before }
    try? await Task.sleep(for: .milliseconds(200))
    let out = sent(s, after: before)
    #expect(out.count == 1)
    #expect(out.first?.text == "")
    #expect(out.first?.attachments.count == 2)
  }

  @Test func textAloneIsOneMessage() async throws {
    let s = store()
    await s.refresh(); await s.open(101)
    let before = mine(s)
    s.send(chatId: 101, text: "just words")
    await until("the message is sent") { s.outbox.pending(chatId: 101).isEmpty && mine(s) > before }
    let out = sent(s, after: before)
    #expect(out.count == 1 && out.first?.text == "just words" && out.first?.attachments.isEmpty == true)
  }
}
