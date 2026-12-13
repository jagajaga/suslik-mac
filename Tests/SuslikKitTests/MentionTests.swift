import Foundation
import Testing
@testable import SuslikKit

/// @-mentions (gateway docs/MENTIONS.md): when "@" opens the picker, the tokens' text and ranges, the Markdown they are
/// drawn from, editing around them, the picker's state and the demo's answers.
@Suite struct MentionTriggerTests {
  func q(_ text: String, caret: Int? = nil, tokens: [NSRange] = []) -> String? {
    MentionTrigger.active(in: text, caret: caret ?? (text as NSString).length, tokens: tokens)?.query
  }

  @Test func opensAtAWordStart() {
    #expect(q("@") == "")
    #expect(q("@gr") == "gr")
    #expect(q("hi @gr") == "gr")
    #expect(q("hi\n@gr") == "gr")
    #expect(q("(@gr") == "gr")
    #expect(q("«@гриша") == "гриша")
    #expect(q("— @ghbif") == "ghbif")
    #expect(q("@Greg Sm") == "Greg Sm", "one space inside a name")
    #expect(q("@meeting:kick") == "meeting:kick")
    #expect(MentionTrigger.active(in: "hi @gr", caret: 6)?.range == NSRange(location: 3, length: 3))
  }

  @Test func notInWordsAddressesOrCode() {
    #expect(q("mail me@x.com") == nil)
    #expect(q("foo@") == nil)
    #expect(q("1@2") == nil)
    #expect(q("`code @x") == nil)
    #expect(q("`a` @x") == "x", "after a closed code span it works again")
    #expect(q("```\nlet @x") == nil)
    #expect(q("@ ") == nil, "a space right after @")
    #expect(q("@greg  smith") == nil, "two spaces end it")
    #expect(q("@gr\nx") == nil, "a new line ends it")
    #expect(q("@a@b") == nil)
    #expect(q(String(repeating: "x", count: 3)) == nil)
    #expect(q("@" + String(repeating: "x", count: 80)) == nil, "too far back")
  }

  @Test func caretMustBeInTheQuery() {
    #expect(q("@greg hello", caret: 3) == "gr")
    #expect(q("@greg", caret: 0) == nil)
  }

  @Test func notATokensOwnAt() {
    let tok = NSRange(location: 3, length: 5)  // "@Greg"
    #expect(q("hi @Greg", tokens: [tok]) == nil)
    #expect(q("hi @Greg @an", tokens: [tok]) == "an")
  }

  /// The types' names, as the picker's chips show them.
  static let appNames: [String: [String]] = MentionQuery.titleKeys.mapValues { [$0] }

  func split(_ q: String) -> (type: String?, text: String) { MentionQuery.split(q, names: Self.appNames) }

  @Test func typePrefixes() {
    #expect(split("meeting:kick") == ("meeting", "kick"))
    #expect(split("m:") == ("meeting", ""))
    #expect(split("Meet: plan") == ("meeting", "plan"))
    #expect(split("Meetings: plan") == ("meeting", "plan"))
    #expect(split("p:greg") == ("person", "greg"))
    #expect(split("fold:x").type == "folder")
    #expect(split("inbox:").type == "inbox")
    #expect(split("10:30").type == nil)
    #expect(split("greg") == (nil, "greg"))
  }

  /// A type is its id or the start of its own name, never a list of other words for it.
  @Test func aPrefixIsTheStartOfTheTypesOwnName() {
    for (t, names) in Self.appNames {
      #expect(MentionQuery.type(t, names: Self.appNames) == t)
      for n in names {
        #expect(MentionQuery.type(n, names: Self.appNames) == t)
        #expect(MentionQuery.type(String(n.dropLast()).uppercased(), names: Self.appNames) == t)
      }
    }
    #expect(MentionQuery.type("f", names: Self.appNames) == nil)  // Files or Folders
    #expect(MentionQuery.type("fo", names: Self.appNames) == "folder")
    #expect(MentionQuery.type("meeting2", names: Self.appNames) == nil)  // not the start of "Meetings"
    #expect(MentionQuery.type("call", names: Self.appNames) == nil)
    #expect(MentionQuery.type("meet") == "meeting")
  }
}

@Suite struct MentionTextTests {
  let greg = Mention(ref: "person:p_greg", label: "Greg Smith", offset: 4, length: 11)

  @Test func refsGiveTypesAndLinks() {
    #expect(MentionRef.type(of: "person:p_1") == "person")
    #expect(MentionRef.deepLink(ref: "person:p_greg") == "suslik://person/p_greg")
    #expect(MentionRef.deepLink(ref: "person:note/People/Гриша Петров.md") == "suslik://note/People/%D0%93%D1%80%D0%B8%D1%88%D0%B0%20%D0%9F%D0%B5%D1%82%D1%80%D0%BE%D0%B2.md")
    #expect(MentionRef.deepLink(ref: "meeting:rec_1", t: 754.6) == "suslik://meeting/rec_1?t=754")
    #expect(MentionRef.deepLink(ref: "chat:12") == "suslik://chat/12")
    #expect(MentionRef.deepLink(ref: "file:f_1") == "suslik://file/f_1")
    #expect(MentionRef.deepLink(ref: "note:Projects/Spring Offsite.md") == "suslik://note/Projects/Spring%20Offsite.md")
    #expect(MentionRef.deepLink(ref: "folder:3") == "suslik://folder/3")
    #expect(MentionRef.deepLink(ref: "inbox:n_1") == "suslik://inbox/n_1")
    #expect(MentionRef.deepLink(ref: "action:x") == nil)
    #expect(SuslikLink(string: MentionRef.deepLink(ref: "meeting:rec_1", t: 60)!) == .meeting("rec_1", t: 60))
    #expect(SuslikLink(string: MentionRef.deepLink(ref: "note:Projects/Spring Offsite.md")!) == .note("Projects/Spring Offsite.md"))
  }

  @Test func validRangesOnly() {
    let text = "Ask @Greg Smith about it"
    #expect(MentionText.valid([greg], in: text) == [greg])
    #expect(MentionText.valid([greg.shifted(by: 1)], in: text).isEmpty, "a range that reads something else")
    #expect(MentionText.valid([greg], in: "Ask").isEmpty, "past the end")
    let bare = Mention(ref: "person:p_greg", label: "Greg Smith", offset: 5, length: 10)
    #expect(MentionText.valid([bare], in: text) == [bare], "the label without @ also counts")
    let overlap = Mention(ref: "chat:1", label: "Greg", offset: 4, length: 5)
    #expect(MentionText.valid([greg, overlap], in: text) == [greg])
  }

  // feature: chat.mentions
  /// The iPhone's plain field: a mention keeps its place when he types before or after it, and goes when he edits it.
  @Test func mentionsFollowEditsAroundThem() {
    let text = "Ask @Greg Smith about it"
    #expect(MentionText.followed([greg], from: text, to: text + " today") == [greg], "typed after it")
    #expect(MentionText.followed([greg], from: text, to: "Please Ask @Greg Smith about it") == [greg.shifted(by: 7)], "typed before it")
    #expect(MentionText.followed([greg], from: text, to: "Ask @Greg Smth about it").isEmpty, "a letter of it deleted")
    #expect(MentionText.followed([greg], from: text, to: "Ask @Greg Smith") == [greg], "the end cut, the mention whole")
    #expect(MentionText.followed([greg], from: text, to: "").isEmpty)
    #expect(MentionText.followed([], from: text, to: "x").isEmpty)
  }

  @Test func utf16Offsets() {
    // An emoji and Cyrillic before it: offsets are UTF-16 units, as the server counts them.
    let text = "👋 Привет @Гриша!"
    let m = Mention(ref: "person:p_g", label: "Гриша", offset: 10, length: 6)
    #expect((text as NSString).substring(with: m.range) == "@Гриша")
    #expect(MentionText.valid([m], in: text) == [m])
  }

  @Test func markdownLinksOverTheRanges() {
    let text = "Ask @Greg Smith about it"
    #expect(MentionText.markdown(text, mentions: [greg]) == "Ask [@Greg Smith](suslik://person/p_greg) about it")
    #expect(MentionText.markdown(text, mentions: []) == text)
    #expect(MentionText.markdown(text, mentions: [greg.shifted(by: 2)]) == text, "a range that does not match stays plain")
    // Markup in a label is escaped: the link shows the label as typed.
    let t2 = "see @Q3 [draft] *plan*_v2"
    let f = Mention(ref: "file:f_1", label: "Q3 [draft] *plan*_v2", offset: 4, length: 21)
    #expect(MentionText.markdown(t2, mentions: [f]) == "see [@Q3 \\[draft\\] \\*plan\\*\\_v2](suslik://file/f_1)")
    let p = Mention(ref: "person:p_x", label: "X", offset: 0, length: 2, deepLink: "suslik://person/a b(c)")
    #expect(MentionText.markdown("@X", mentions: [p]) == "[@X](suslik://person/a%20b%28c%29)")
  }

  @Test func trimmingMovesTheRanges() {
    let r = MentionText.trimmed("  \nAsk @Greg Smith  \n", mentions: [greg.shifted(by: 3)])
    #expect(r.text == "Ask @Greg Smith")
    #expect(r.mentions == [greg])
    #expect(MentionText.trimmed("   ", mentions: [greg]).mentions.isEmpty)
  }

  @Test func commentsKeepTheNotesMentions() {
    let note = "Ask @Greg Smith"
    let display = "1. *«x»* → y\n\n" + note
    let moved = MentionText.moved([greg], note: note, into: display)
    #expect(moved.count == 1)
    #expect((display as NSString).substring(with: moved[0].range) == "@Greg Smith")
  }

  @Test func composerTextRoundTrip() {
    let text = "Ask @Greg Smith and @Kick-off meeting"
    let kick = Mention(ref: "meeting:rec_kickoff", label: "Kick-off meeting", offset: 20, length: 17, t: 115)
    let s = MentionText.attributed(text, mentions: [greg, kick])
    #expect(MentionText.tokenRanges(s) == [greg.range, kick.range])
    let back = MentionText.serialize(s)
    #expect(back.text == text)
    #expect(back.mentions.map(\.ref) == ["person:p_greg", "meeting:rec_kickoff"])
    #expect(back.mentions[1].t == 115)
    #expect(back.mentions[0].type == "person")
    // A token whose text was changed anyway is not a mention any more.
    s.replaceCharacters(in: NSRange(location: 5, length: 1), with: "K")
    #expect(MentionText.serialize(s).mentions.map(\.ref) == ["meeting:rec_kickoff"])
  }

  @Test func twoTokensSideBySideStayTwo() {
    let s = NSMutableAttributedString(string: "@A@B")
    s.addAttribute(.suslikMention, value: MentionToken(ref: "chat:1", label: "A"), range: NSRange(location: 0, length: 2))
    s.addAttribute(.suslikMention, value: MentionToken(ref: "chat:2", label: "B"), range: NSRange(location: 2, length: 2))
    #expect(MentionText.serialize(s).mentions.map(\.ref) == ["chat:1", "chat:2"])
  }

  @Test func sendBodyAndDecoding() throws {
    var m = greg; m.t = nil
    #expect(m.sendJSON["ref"] as? String == "person:p_greg")
    #expect(m.sendJSON["offset"] as? Int == 4)
    #expect(m.sendJSON["t"] == nil)
    let json = #"{"id":5,"chatId":1,"role":"user","text":"Ask @Greg Smith","date":1,"mentions":[{"type":"person","ref":"person:p_greg","label":"Greg Smith","offset":4,"length":11,"deepLink":"suslik://person/p_greg"}]}"#
    let msg = try JSONDecoder().decode(Message.self, from: Data(json.utf8))
    #expect(msg.mentions.count == 1)
    #expect(msg.mentions[0].link == "suslik://person/p_greg")
    let old = try JSONDecoder().decode(Message.self, from: Data(#"{"id":5,"text":"x"}"#.utf8))
    #expect(old.mentions.isEmpty)
  }

  @Test func draftsAndOutboxKeepThem() throws {
    let d = ChatDraft(text: "Ask @Greg Smith", mentions: [greg.shifted(by: 0)])
    let back = try JSONDecoder().decode(ChatDraft.self, from: JSONEncoder().encode(d))
    #expect(back.mentions?.first?.ref == "person:p_greg")
    let older = try JSONDecoder().decode(ChatDraft.self, from: Data(#"{"text":"hi","files":[]}"#.utf8))
    #expect(older.mentions == nil)
    var p = PendingSend(chatId: 1, text: "Ask @Greg Smith")
    p.mentions = [greg]
    let saved = try JSONDecoder().decode(PendingSend.self, from: JSONEncoder().encode(p))
    #expect(saved.localMessage.mentions == [greg])
  }
}

@Suite struct MentionEditTests {
  let tok = NSRange(location: 4, length: 6)  // "ask @Greg1 x"

  @Test func oneBackspaceTakesTheToken() {
    #expect(MentionEdit.expanded(NSRange(location: 9, length: 1), tokens: [tok]) == tok)
    #expect(MentionEdit.expanded(NSRange(location: 4, length: 1), tokens: [tok]) == tok, "Delete before it")
    #expect(MentionEdit.expanded(NSRange(location: 2, length: 4), tokens: [tok]) == NSRange(location: 2, length: 8))
    #expect(MentionEdit.expanded(NSRange(location: 10, length: 1), tokens: [tok]) == NSRange(location: 10, length: 1), "the space after it")
    #expect(MentionEdit.expanded(NSRange(location: 10, length: 0), tokens: [tok]) == NSRange(location: 10, length: 0), "typing after it")
    #expect(MentionEdit.expanded(NSRange(location: 4, length: 0), tokens: [tok]) == NSRange(location: 4, length: 0), "typing before it")
    #expect(MentionEdit.expanded(NSRange(location: 6, length: 0), tokens: [tok]) == tok, "typing inside replaces it")
  }

  @Test func theCaretStepsOver() {
    // → from the token's start lands after it; ← from its end lands before it; a click inside goes to the near... edge it came from.
    #expect(MentionEdit.snapped(NSRange(location: 5, length: 0), from: NSRange(location: 4, length: 0), tokens: [tok]) == NSRange(location: 10, length: 0))
    #expect(MentionEdit.snapped(NSRange(location: 9, length: 0), from: NSRange(location: 10, length: 0), tokens: [tok]) == NSRange(location: 4, length: 0))
    #expect(MentionEdit.snapped(NSRange(location: 2, length: 0), from: NSRange(location: 4, length: 0), tokens: [tok]) == NSRange(location: 2, length: 0))
    // A selection takes whole tokens.
    #expect(MentionEdit.snapped(NSRange(location: 6, length: 6), from: NSRange(location: 6, length: 0), tokens: [tok]) == NSRange(location: 4, length: 8))
  }
}

@Suite struct MentionPlacementTests {
  /// The picker stays over the composer at every window width (the chat's narrowest composer is 340 points).
  @Test func insideTheComposerAtEveryWidth() {
    for composer in [300.0, 340, 360, 560, 860] as [CGFloat] {
      let w = MentionPlacement.width(within: composer, preferred: 360)
      #expect(w <= composer)
      for anchor in stride(from: 0 as CGFloat, through: composer, by: 7) {
        let x = MentionPlacement.x(anchor: anchor, pickerWidth: w, within: composer)
        #expect(x >= 0 && x + w <= composer + 0.001, "composer \(composer), @ at \(anchor)")
        if anchor >= 12 && anchor - 12 + w <= composer { #expect(x == anchor - 12, "opens at the @ when it fits") }
      }
    }
  }
}

@MainActor @Suite struct MentionPickerTests {
  func item(_ ref: String, _ title: String) -> MentionItem { MentionItem(find: FindItem(type: MentionRef.type(of: ref), ref: ref, title: title)) }

  @Test func typeAheadDropsStaleAnswers() async {
    let calls = Calls()
    let slow = SearchPaletteModelTests.Gate()
    let model = MentionPickerModel(search: { q, type, chat in
      await calls.add("\(q)|\(type ?? "")|\(chat ?? 0)")
      // Not cancellable: a request already out answers late anyway.
      if q == "g" { await slow.wait(); await calls.add("answered g") }
      return MentionResults(text: q, items: [MentionItem(find: FindItem(type: "person", ref: "person:\(q)", title: q))])
    }, sleep: { _ in })
    model.chatId = 7
    model.update(query: "g")
    // Its request is out (however long the Mac takes to get there).
    await until("the search for g out") { await calls.all.contains("g||7") }
    model.update(query: "gr")
    await model.settle()
    #expect(model.items.map(\.ref) == ["person:gr"])
    // g answers now, after gr: dropped.
    await slow.open()
    await until("g answered") { await calls.all.contains("answered g") }
    await never("the late answer for g shown", within: .milliseconds(100)) { model.items.map(\.ref) != ["person:gr"] }
    #expect(model.items.map(\.ref) == ["person:gr"], "the slow answer for g came late and was dropped")
    #expect(await calls.all.contains("gr||7"))
    model.close()
    #expect(!model.isOpen)
    #expect(model.items.isEmpty)
  }

  @Test func keysWrapAndTypesCycle() async {
    let model = MentionPickerModel(search: { q, type, _ in
      MentionResults(text: q, type: type, items: [MentionItem(find: FindItem(type: "person", ref: "person:a", title: "A")),
                                                  MentionItem(find: FindItem(type: "chat", ref: "chat:1", title: "B"))])
    }, sleep: { _ in })
    model.update(query: "")
    await model.settle()
    #expect(model.selected == 0)
    model.move(-1)
    #expect(model.selected == 1)
    model.move(1)
    #expect(model.selected == 0)
    model.cycleType(1)
    #expect(model.type == "person")
    await model.settle()
    #expect(model.shownType == "person")
    model.cycleType(-1)
    #expect(model.type == nil)
    model.cycleType(-1)
    #expect(model.type == "inbox", "Shift-Tab from All goes to the last type")
  }

  @Test func aTypedPrefixLightsItsChip() async {
    let model = MentionPickerModel(search: { q, type, _ in MentionResults(text: "kick", type: "meeting") }, sleep: { _ in })
    model.update(query: "meeting:kick")
    #expect(model.shownType == "meeting", "lit at once, before the answer")
    await model.settle()
    #expect(model.shownType == "meeting")
  }

  @Test func nothingAfterASpaceGivesUp() async {
    let model = MentionPickerModel(search: { q, _, _ in MentionResults(text: q) }, sleep: { _ in })
    model.update(query: "zzz")
    await model.settle()
    #expect(!model.givesUp, "still typing a word")
    model.update(query: "zzz ")
    await model.settle()
    #expect(model.givesUp)
  }

  @Test func theDemoAnswersLikeTheGateway() async throws {
    let demo = DemoBackend(wordDelay: 0)
    let r = try await demo.mentions("fairw")
    #expect(r.items.first?.ref == "person:p_marcus")
    #expect(r.items.first?.label == "Marcus Fairweather")
    #expect(!r.items.contains { $0.type == "message" || $0.type == "action" })
    let typed = try await demo.mentions("meeting:kick")
    #expect(typed.type == "meeting")
    #expect(typed.items.allSatisfy { $0.type == "meeting" })
    #expect(typed.items.first?.ref == "meeting:rec_kickoff")
    let chip = try await demo.mentions("", type: "person")
    #expect(!chip.items.isEmpty && chip.items.allSatisfy { $0.type == "person" })
    let empty = try await demo.mentions("")
    #expect(empty.items.count >= 4, "just @ suggests")
    let moment = try await demo.mentions("semester")
    #expect(moment.items.first?.t != nil, "a meeting found by its transcript is mentioned at that moment")
    // The send keeps them, with their links, as the gateway does.
    let m = try await demo.send(chatId: 104, clientId: "c-mention", text: "Ask @Marcus Fairweather", fileIds: [], replyTo: nil, prompt: nil,
                                mentions: [Mention(ref: "person:p_marcus", label: "Marcus Fairweather", offset: 4, length: 19)])
    #expect(m.mentions.first?.deepLink == "suslik://person/p_marcus")
  }
}

actor Calls {
  var all: [String] = []
  func add(_ s: String) { all.append(s) }
}
