import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// A reply's row and sources, a "Learned" notice, Select mode and what a chat is about (its details sheet and its
/// meeting bar) on the iPhone, on the demo backend.
@MainActor @Suite(.serialized) struct ChatAboutPhoneTests {
  private func store() async throws -> Store {
    let m = PhoneModel()
    m.open(Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), persist: false)
    let s = try #require(m.store)
    for _ in 0..<100 where s.chats.count < 3 { try await Task.sleep(for: .milliseconds(20)) }
    return s
  }

  private static func until(_ what: () -> Bool) async throws {
    for _ in 0..<150 where !what() { try await Task.sleep(for: .milliseconds(20)) }
  }

  // feature: chat.sources
  /// The demo's summary reply names a person and the kick-off meeting: both are sources, in reading order, each with
  /// its disc's look and a link the app opens.
  @Test func aReplysSourcesAreItsLinks() async throws {
    let s = try await store()
    await s.open(101)
    let reply = try #require(s.timeline(101).first { $0.fromBot && $0.text.contains("kick-off") })
    let sources = Markdown.sources(reply.text)
    #expect(sources.map(\.kind) == [.person, .meeting])
    #expect(sources.map(\.target) == ["p_marcus", "rec_kickoff"])
    #expect(sources.allSatisfy { !$0.kind.name.isEmpty && !$0.kind.symbol.isEmpty && Platform.isOwnLink($0.url) })
  }

  // feature: chat.answer_row
  /// The row's ⋯ menu: Forward and Select Messages go to the chat's own sheet and Select mode; Favourites stars the
  /// reply.
  @Test func theAnswerRowsActionsReachTheChat() async throws {
    let s = try await store()
    await s.open(101)
    let reply = try #require(s.timeline(101).last { $0.fromBot && $0.id > 0 })
    var forwarded: [Int64] = [], selected: [Int64] = []
    let acts = MessageActs(forward: { forwarded.append($0.id) }, select: { selected.append($0.id) })
    acts.forward(reply)
    acts.select(reply)
    #expect(forwarded == [reply.id] && selected == [reply.id])
    let starred = !reply.favourite
    await s.setFavourite(reply, starred)
    try await Self.until { s.timeline(101).first { $0.id == reply.id }?.favourite == starred }
    #expect(s.timeline(101).first { $0.id == reply.id }?.favourite == starred)
  }

  // feature: chat.skill_notices
  /// The Mail triage chat's "💾 Learned" notice: its skill's name a link to the skill at that change, which the app
  /// opens as the skill's page.
  @Test func aLearnedNoticeLinksItsSkill() async throws {
    let s = try await store()
    await s.open(103)
    let notice = try #require(s.timeline(103).first { !SkillNotice.names($0.text).isEmpty })
    #expect(SkillNotice.names(notice.text) == ["gmail-bulk-triage"])
    let linked = SkillNotice.linkify(notice.text, dateSec: notice.date)
    #expect(linked.contains("[gmail-bulk-triage](suslik://skill/gmail-bulk-triage?at="))
    let m = PhoneModel()
    m.openDemo()
    let link = try #require(URL(string: SkillNotice.link("gmail-bulk-triage", dateSec: notice.date)))
    m.handle(link)
    #expect(m.skillRequest?.name == "gmail-bulk-triage")
    let chat = try #require(s.chat(103))
    #expect(ChatAbout(chat: chat, messages: s.timeline(103)).skills.map(\.name) == ["gmail-bulk-triage"])
  }

  // feature: chat.message_actions
  /// Select mode's bar on two replies: Copy takes both, oldest first; Favourites stars both; Delete takes both away.
  @Test func severalPickedMessages() async throws {
    let s = try await store()
    await s.open(101)
    let replies = Array(s.timeline(101).filter { $0.fromBot && $0.id > 0 }.suffix(2))
    try #require(replies.count == 2)
    #expect(Store.copyText(replies.reversed()) == replies.map(\.text).joined(separator: "\n\n"))
    for m in replies where !m.favourite { await s.setFavourite(m, true) }
    let ids = Set(replies.map(\.id))
    try await Self.until { s.timeline(101).filter { ids.contains($0.id) }.allSatisfy(\.favourite) }
    #expect(s.timeline(101).filter { ids.contains($0.id) }.allSatisfy { $0.favourite })
    await s.deleteMessages(chatId: 101, ids: Array(ids))
    try await Self.until { !s.timeline(101).contains { ids.contains($0.id) } }
    #expect(!s.timeline(101).contains { ids.contains($0.id) })
  }

  // feature: chat.inspector
  /// The details of the demo's first chat: its two meetings, the person its reply names; a chat made from two others
  /// lists them; the files are this chat's.
  @Test func whatAChatIsAbout() async throws {
    let s = try await store()
    await s.open(101)
    let chat = try #require(s.chat(101))
    let about = ChatAbout(chat: chat, messages: s.timeline(101))
    #expect(about.meetingIds == ["rec_kickoff", "rec_coffee"])
    #expect(about.people.map(\.id) == ["p_marcus"])
    #expect(about.sourceChatIds.isEmpty && !about.isEmpty)
    let merged = try #require(s.chats.first { !$0.sourceChatIds.isEmpty })
    await s.open(merged.id)
    #expect(ChatAbout(chat: merged, messages: s.timeline(merged.id)).sourceChatIds == [101, 104])
    let files = FilesModel(backend: s.backend, chatId: 101)
    #expect(files.scope == 101)
  }

  // feature: chat.meeting_context
  /// The bar over a meeting chat names its meetings from the list of meetings; Discuss in a Chat makes a chat about a
  /// meeting, and that chat's bar shows it.
  @Test func aMeetingChatsBarAndDiscuss() async throws {
    let s = try await store()
    let recordings = try await s.backend.recordings()
    let chat = try #require(s.chat(101))
    #expect(chat.meetingIds.allSatisfy { id in recordings.contains { $0.id == id } })
    let id = try await s.discuss(meetings: ["rec_kickoff"])
    #expect(s.chat(id)?.meetingIds == ["rec_kickoff"])
  }
}
