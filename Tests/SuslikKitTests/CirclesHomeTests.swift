import CirclesCore
import Foundation
import Testing
@testable import SuslikKit

// feature: circles.settings
// feature: circles.edit
// His name and his home zone, without which no answer is drafted (one save, the name first), and a person moved between
// circles (both circles' lists in one envelope). Every name is invented.

@MainActor @Suite(.serialized) struct CirclesHomeTests {
  private func sent(_ server: CirclesServer) throws -> [Envelope.Signed] { try server.bodies("api/v1/circles/changes").map { try Envelope.Signed(wire: $0) } }
  private func ops(_ s: Envelope.Signed) -> [String] { s.leaves.compactMap { $0.leaf["op"]?.string } }

  /// His server was made anew and this device still holds an earlier set-up's pages: none of them is shown, nothing says
  /// "Couldn't update", and the pages come once circles is set up.
  @Test func anEarlierSetUpsPagesGoWithIt() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    await m.loadCircles(); await m.loadAskers(); await m.loadSettings(); await m.loadAsks()
    let all = [m.asksFresh, m.circlesFresh, m.askersFresh, m.settingsFresh]
    #expect(m.circlesAnswer != nil && m.asksAnswer != nil && !m.openCards.isEmpty && !m.notSetUp)
    server.unset()
    await m.loadState()
    await m.loadCircles(); await m.loadAskers(); await m.loadSettings(); await m.loadAsks()
    #expect(m.notSetUp && m.banner == "banner.no_genesis" && !m.word("enrol").isEmpty)
    #expect(m.circlesAnswer == nil && m.asksAnswer == nil && m.askersAnswer == nil && m.settingsAnswer == nil && m.openCards.isEmpty)
    #expect(Freshness.indicator(of: all) == nil && all.allSatisfy { $0.problem == nil }, "nothing failed")
    server.unset(false)
    await m.loadState()
    await m.loadCircles(); await m.loadAsks()
    #expect(!m.notSetUp && m.circlesAnswer != nil && !m.openCards.isEmpty)
  }

  /// Neither is signed: both are asked for, and one save signs both, the name first, whose op the envelope has.
  @Test func bothGoInOneSave() async throws {
    let server = CirclesServer(lang: "en", needsSigned: false), m = await circlesModel(server), said = Said()
    m.device.demoPrompt = { said.add($0) }
    m.accountName = "Alex Example"
    #expect(m.answerNeeds == [.name, .zone] && m.ledger.ownerName == nil && m.ledger.home == nil)
    #expect(AnswerNeed.allCases.map(m.needLine) == ["Not set: no answer is drafted until you give one", "Not set: answers about your days wait until you choose it"])
    #expect(await m.setAnswerNeeds(name: " Alex ", zone: "Asia/Tbilisi"))
    let s = try #require(try sent(server).last), row = try #require(s.leaves.last?.leaf["body"]?["sha"]?.string)
    #expect(ops(s) == ["owner.name", "home.set"] && s.env["op"]?.string == "owner.name" && said.all == ["Alex, Tbilisi, Georgia"])
    let text = try #require(server.body("api/v1/circles/changes")?["content"]?[row]?["text"]?.string)
    #expect(try Value.parse(json: Data(text.utf8)) == ["tz": "Asia/Tbilisi", "days": .array(Array(repeating: .null, count: 7))], "the server's own parts of the day")
    #expect(m.answerNeeds.isEmpty && m.ledger.ownerName == "Alex" && m.ledger.ownerLang == "en" && m.ledger.home?.tz == "Asia/Tbilisi")
  }

  /// One of them signed: only the other is asked for, and only it is signed.
  @Test func oneSignedLeavesOnlyTheOther() async throws {
    let server = CirclesServer(lang: "en", needsSigned: false), m = await circlesModel(server)
    #expect(await m.setAnswerNeeds(name: "Alex"))
    #expect(m.answerNeeds == [.zone])
    #expect(await m.setAnswerNeeds(zone: "Europe/Berlin"))
    let last = try #require(try sent(server).last)
    #expect(ops(last) == ["home.set"] && last.env["op"]?.string == "home.set" && m.answerNeeds.isEmpty)
  }

  /// A new zone: the confirmation says the old and the new one, and the hours he signed stay.
  @Test func aNewZoneKeepsHisDays() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server), said = Said()
    #expect(m.answerNeeds.isEmpty && m.ledger.home?.tz == "Europe/Berlin")
    var home = CirclesHome(tz: "Europe/Berlin")
    home.days[0] = [.init(7 * 60, 12 * 60), .init(12 * 60, 17 * 60), .init(17 * 60, 24 * 60)]
    let row = ContentRow(home.text)
    _ = await m.signed(op: "home.set", leaves: [m.leaf("changes", "home.set", "home", ["sha": .text(row.hash)])], path: "api/v1/circles/changes",
                       extra: CirclesModel.content([row]), target: "home", reason: "")
    m.device.demoPrompt = { said.add($0) }
    #expect(await m.setAnswerNeeds(zone: "America/New_York"))
    home.tz = "America/New_York"
    #expect(m.ledger.home == home && said.all == ["Berlin, Germany → New York, United States"])
  }

  /// A zone is shown as its city and country in the words' language, from CLDR, never as its IANA name.
  @Test func aZoneIsItsCityAndCountry() async throws {
    let en = Locale(identifier: "en_GB"), ru = Locale(identifier: "ru")
    #expect(ZonePlace.region(of: "Europe/Berlin") == "DE" && ZonePlace.region(of: "America/New_York") == "US" && ZonePlace.region(of: "UTC") == nil)
    #expect(ZonePlace.name("Europe/Berlin", locale: en) == "Berlin, Germany" && ZonePlace.name("Asia/Tbilisi", locale: en) == "Tbilisi, Georgia")
    #expect(ZonePlace.name("Europe/Berlin", locale: ru) == "Берлин, Германия" && ZonePlace.name("Asia/Tbilisi", locale: ru) == "Тбилиси, Грузия")
    for z in CirclesHome.zones {
      for l in [en, ru] {
        let n = ZonePlace.name(z, locale: l)
        #expect(!n.isEmpty && !n.contains("/") && !n.contains("_"), "\(z): \(n)")
        if let r = ZonePlace.region(of: z), let country = l.localizedString(forRegionCode: r) { #expect(n.hasSuffix(country), "\(z): \(n)") }
      }
    }
    let rus = await circlesModel(CirclesServer(lang: "ru")), ens = await circlesModel(CirclesServer(lang: "en"))
    #expect(rus.zoneName("Europe/Berlin") == "Берлин, Германия" && ens.zoneName("Europe/Berlin") == "Berlin, Germany")
    #expect(rus.zones(matching: "Берлин") == ["Europe/Berlin"] && ens.zones(matching: "Tbilisi, Georgia") == ["Asia/Tbilisi"])
  }

  /// Signed offline it waits, and neither is asked for meanwhile.
  @Test func signedOfflineNeitherIsAskedAgain() async throws {
    let server = CirclesServer(lang: "en", needsSigned: false), m = await circlesModel(server)
    server.down()
    #expect(await m.setAnswerNeeds(name: "Alex", zone: "Europe/Berlin"))
    #expect(m.answerNeeds.isEmpty && m.waits(for: "owner.name") && m.waits(for: "home.set") && m.ledger.ownerName == nil)
    m.discard(try #require(m.queue.pending.first?.id))
    #expect(m.answerNeeds == [.name, .zone], "taken back, both are missing again")
  }

  /// Only a place's IANA name is a zone, and only a name that shows all it holds is signed.
  @Test func whatIsNoZoneOrNoNameIsNotSigned() async throws {
    let server = CirclesServer(lang: "en", needsSigned: false), m = await circlesModel(server)
    for z in ["EST", "GMT+3", "GMT", "Etc/GMT-3", "Europe/Nowhere", "europe/lisbon", ""] {
      #expect(!CirclesHome.isZone(z) && !CirclesHome(tz: z).valid, "\(z)")
      #expect(await m.setAnswerNeeds(zone: z) == false)
    }
    for n in ["", "  ", "Al\u{202E}ex", "Al\nex"] { #expect(await m.setAnswerNeeds(name: n, zone: "Europe/Berlin") == false, "\(n)") }
    #expect(server.writes.isEmpty)
    #expect(CirclesHome.isZone("UTC") && CirclesHome.zones.contains("Europe/Berlin") && CirclesHome.zones.allSatisfy(CirclesHome.isZone))
    #expect(m.zones(matching: "new york") == ["America/New_York"] && m.zones(matching: "Europe/Berlin") == ["Europe/Berlin"])
    #expect(m.zones(matching: "zzz").isEmpty && m.zones(matching: " ").isEmpty && m.zones(matching: "e").count == 6)
    #expect(m.deviceZone == "Europe/Berlin")
  }

  /// A home.set this app could not show (a zone it does not know) is signed by nothing here.
  @Test func aHomeItCannotShowIsRefused() async throws {
    let m = await circlesModel(CirclesServer(lang: "en"))
    for (text, word) in [(CirclesHome(tz: "Europe/Berlin").text, nil), (#"{"tz":"EST","days":[]}"#, "grant.unshown"), ("x", "grant.unshown")] as [(String, String?)] {
      let row = ContentRow(text), l = m.leaf("changes", "home.set", "home", ["sha": .text(row.hash)])
      #expect(m.unshown(l, beside: [l], content: .object([row.hash: row.row])) == word, "\(text)")
    }
  }

  // MARK: one circle per person

  private func lists(_ s: Envelope.Signed) -> [String: [String]] {
    Dictionary(uniqueKeysWithValues: s.leaves.filter { $0.leaf["op"]?.string == "circle.members" }.map {
      ($0.leaf["body"]?["circle"]?.string ?? "", $0.leaf["body"]?["people"]?.array?.compactMap(\.string) ?? [])
    })
  }

  /// Ticked in a circle's own list, a person leaves the other one in the same envelope: the old list first, then the new,
  /// then what was remembered taken back; the confirmation names the circle they leave. Each person is in one list.
  @Test func aTickTakesAPersonOutOfTheOtherCircle() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server), said = Said()
    let wide = CirclesLedger.Widening(person: "pe_MARCOAAA", intent: "whereabouts", contour: nil, precision: "city", fromAsk: nil, obj: "widen:pe_MARCOAAA:whereabouts")
    let body: Value = ["person": "pe_MARCOAAA", "intent": "whereabouts", "contour": .null, "precision": "city", "from_ask": .null, "once": false, "void": false]
    _ = await m.signed(op: "policy.widen", leaves: [m.leaf("release", "policy.widen", wide.obj, body)], path: "api/v1/circles/changes", target: wide.obj, reason: "")
    #expect(m.ledger.widenings("pe_MARCOAAA").count == 1)
    m.device.demoPrompt = { said.add($0) }
    let now = m.ledger.members("tc_CLOSEAAA") + ["pe_MARCOAAA", "pe_SAMOAAAA"]
    #expect(m.leaving(now, for: "tc_CLOSEAAA").map(m.leavingLine) == ["Marco Rossi leaves “Work”", "Sam Okafor leaves “Work”"])
    await m.saveCircle("tc_CLOSEAAA", name: nil, urgent: nil, policy: nil, members: now)
    let s = try #require(try sent(server).last)
    #expect(ops(s) == ["circle.members", "circle.members", "policy.widen"] && s.env["op"]?.string == "circle.members")
    #expect(s.leaves.first?.leaf["obj"]?.string == "members:tc_WORKAAAA" && lists(s) == ["tc_WORKAAAA": [], "tc_CLOSEAAA": now], "the old circle once, and first")
    #expect(s.leaves.last?.leaf["body"]?["void"]?.bool == true && m.ledger.widenings("pe_MARCOAAA").isEmpty)
    #expect(said.all == ["Marco Rossi leaves “Work”; Sam Okafor leaves “Work”"])
    for p in now { #expect(m.ledger.lists(of: p) == ["tc_CLOSEAAA"], "\(p)") }
    #expect(!server.asked.contains { $0.method == "PUT" && $0.path.hasSuffix("/members") })
  }

  /// With other changes in the same Save the circle's own come first, in an envelope of their own: its route takes no
  /// other circle's list. Cancelled there, nobody moves.
  @Test func aSaveThatAlsoMovesSomeoneIsTwoEnvelopes() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let now = m.ledger.members("tc_CLOSEAAA") + ["pe_MARCOAAA"]
    await m.saveCircle("tc_CLOSEAAA", name: "Old friends", urgent: nil, policy: nil, members: now)
    let first = try Envelope.Signed(wire: try #require(server.body("api/v1/trust-circles/tc_CLOSEAAA")))
    let last = try #require(try sent(server).last)
    #expect(ops(first) == ["circle.name"] && lists(last) == ["tc_WORKAAAA": ["pe_SAMOAAAA"], "tc_CLOSEAAA": now])
    #expect(m.notice == nil && m.circleName("tc_CLOSEAAA") == "Old friends" && m.ledger.circle(of: "pe_MARCOAAA") == "tc_CLOSEAAA")
    let writes = server.writes.count, asked = Mutexed(0)
    m.device.demoPrompt = { _ in
      asked.add()
      if asked.value == 1 { throw ApproverDevice.Failure.cancelled }
    }
    await m.saveCircle("tc_WORKAAAA", name: "Office", urgent: nil, policy: nil, members: ["pe_SAMOAAAA", "pe_MARCOAAA"])
    #expect(asked.value == 1 && server.writes.count == writes && m.ledger.circle(of: "pe_MARCOAAA") == "tc_CLOSEAAA")
  }

  /// A new circle made with someone of another one: the circle first, then the move.
  @Test func aNewCircleTakesAPersonFromAnother() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    var p = CirclesLedger.Policy()
    p.intents = ["availability": "free_busy_day"]
    let id = try #require(await m.createCircle(name: "Climbing club", urgent: false, policy: p, members: ["pe_MARCOAAA"]))
    #expect(ops(try Envelope.Signed(wire: try #require(server.body("api/v1/trust-circles")))) == ["circle.name", "policy.set"])
    #expect(lists(try #require(try sent(server).last)) == ["tc_WORKAAAA": ["pe_SAMOAAAA"], id: ["pe_MARCOAAA"]])
    #expect(m.ledger.lists(of: "pe_MARCOAAA") == [id])
  }

  /// A person an earlier build left in two lists, where the senders release nothing to them, is taken off the older one
  /// by the next save of the newer.
  @Test func aPersonInTwoListsIsPutRight() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    let both = ["pe_DANAAAAA", "pe_PRIYAAAA", "pe_NOORAAAA", "pe_MARCOAAA"]
    _ = await m.signed(op: "circle.members", leaves: [m.leaf("release", "circle.members", "members:tc_CLOSEAAA", ["circle": "tc_CLOSEAAA", "people": .array(both.map { .text($0) })])],
                       method: "PUT", path: "api/v1/trust-circles/tc_CLOSEAAA/members", target: "tc_CLOSEAAA", reason: "")
    #expect(m.ledger.lists(of: "pe_MARCOAAA").count == 2)
    await m.move("pe_MARCOAAA", to: "tc_CLOSEAAA")
    #expect(m.ledger.lists(of: "pe_MARCOAAA") == ["tc_CLOSEAAA"] && m.ledger.members("tc_CLOSEAAA") == both)
    await m.move("pe_MARCOAAA", to: nil)
    let last = try #require(try sent(server).last)
    #expect(m.ledger.lists(of: "pe_MARCOAAA").isEmpty && ops(last) == ["circle.members"])
  }

  /// Urgent and the list changed together: one envelope on the circle's own route, not the list's.
  @Test func urgentAndTheListGoToTheCirclesRoute() async throws {
    let server = CirclesServer(lang: "en"), m = await circlesModel(server)
    await m.saveCircle("tc_WORKAAAA", name: nil, urgent: true, policy: nil, members: ["pe_SAMOAAAA"])
    #expect(m.notice == nil && m.ledger.circleUrgent("tc_WORKAAAA") && m.ledger.members("tc_WORKAAAA") == ["pe_SAMOAAAA"])
    #expect(server.writes.last?.method == "PATCH" && server.writes.last?.path == "api/v1/trust-circles/tc_WORKAAAA")
  }
}

/// What each confirmation said.
/// What the system's sheet said, in order.
final class Said: @unchecked Sendable {
  private let lock = NSLock()
  private var lines: [String] = []
  func add(_ s: String) { lock.withLock { lines.append(s) } }
  var all: [String] { lock.withLock { lines } }
}
