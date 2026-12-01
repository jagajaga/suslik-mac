import Foundation
import Testing
@testable import SuslikKit

/// What both apps' person pages show (feature: people.person): the line under the name, what a contact opens, the
/// meetings newest first, the chats that name them, and Chat About This Person.
@Suite struct PersonPageTests {
  @Test func aContactOpensWhatItIs() {
    let c = { (kind: String, value: String) in PersonDossier.Contact(kind: kind, value: value) }
    #expect(c("email", "marcus@example.com").url?.absoluteString == "mailto:marcus@example.com")
    #expect(c("phone", "+44 (20) 7946-0000").url?.absoluteString == "tel:+442079460000")
    #expect(c("telegram", "@marcus_f").url?.absoluteString == "https://t.me/marcus_f")
    // Anything that is not a plain username, and kinds it does not know, are text only.
    #expect(c("telegram", "Marcus F").url == nil)
    #expect(c("address", "12 Quay Street").url == nil)
    #expect(c("email", "a@b.c").symbol == "envelope" && c("phone", "1").symbol == "phone" && c("telegram", "x").symbol == "paperplane")
  }

  @Test func theLineUnderTheName() {
    let e = PersonEntry(id: "v_a", name: "A", meetings: 4, lastSeen: nil)
    #expect(PeopleBook.meta(entry: e, dossier: nil, aliases: []) == "4 meetings")
    #expect(PeopleBook.meta(entry: e, dossier: nil, aliases: ["Al", "Ali"]) == "4 meetings · Also Al, Ali")
    #expect(PeopleBook.meta(entry: nil, dossier: nil, aliases: []).isEmpty)
  }

  @Test func meetingsNewestFirst() {
    let r = { (id: String, t: Double?) in Recording(id: id, title: id, start: t.map { Date(timeIntervalSince1970: $0) }, duration: nil) }
    #expect(PeopleBook.newestFirst([r("old", 1), r("none", nil), r("new", 9)]).map(\.id) == ["new", "old", "none"])
  }

  @Test func chatsThatNameThem() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let found = await demo.personChats(name: "Sample", aliases: ["sample", "Sa"])
    // "sample" is the same name and "Sa" too short: one search, each message once, newest first.
    #expect(!found.isEmpty && found.count <= 40)
    #expect(Set(found.map { "\($0.chatId):\($0.id)" }).count == found.count)
    #expect(found.map(\.date) == found.map(\.date).sorted(by: >))
  }

  @MainActor @Test func chatAboutTheirMeetings() async throws {
    let store = Store(session: Session(server: "demo", token: "demo", ownerName: "A", botName: "B"), backend: DemoBackend(wordDelay: 0), outbox: Outbox(url: nil))
    let id = try #require(try await store.chatAbout(personId: "p_marcus", meetings: ["rec_kickoff"]))
    #expect(store.chat(id)?.meetingIds == ["rec_kickoff"])
    // Nobody's meetings: a new chat.
    #expect(try await store.chatAbout(personId: "p_x", meetings: []) != nil)
  }
}
