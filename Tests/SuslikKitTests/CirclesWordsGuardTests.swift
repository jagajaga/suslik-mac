import CirclesCore
import Foundation
import SuslikKit
import Testing

// feature: asks.list
// Every word a circles screen reads is in a vendored words file, in every language the file has: desk-core's
// (frontdesk/core_words.json, `word("…")`) or the language pack's app-local words (frontdesk/vectors/words.json,
// `local("…")`, `w("…")`); a counted one (`word("…", n: …)`) in each of its language's plural forms ("<key>#one"…),
// read through the one plural reader, never filled by hand; and each language's words name it ("lang"). A word the app holds itself until the pack has it (LocalWords.fallbacks) fails here on
// its own, so the PR cannot ship green with a local string: re-vendor once the pack has it, then delete the fallback.

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

@Suite struct CirclesWordsGuardTests {
  /// What is wrong, as one line each (none: all is well).
  /// [pack]: the language pack's keys by language; [served]: desk-core's keys by language; [localKeys], [servedKeys]:
  /// the keys the screens read from each; [fallbacks]: the keys the app holds itself for now.
  static func problems(pack: [String: Set<String>], served: [String: Set<String>], localKeys: Set<String>, servedKeys: Set<String>,
                       countedKeys: Set<String> = [], servedLangs: [String: String] = [:], fallbacks: Set<String>,
                       pending: Set<String> = [], localPending: Set<String> = []) -> [String] {
    var out: [String] = []
    // an app-local word the app holds until the pack has it (LocalWords.pending)
    for k in localPending.sorted() where !pack.isEmpty && pack.values.allSatisfy({ $0.contains(k) }) {
      out.append("\(k) is in the vendored words.json now: delete it from LocalWords.pending")
    }
    // a desk-core word the app holds a placeholder for until fd-core sends it (CirclesModel.pendingWords)
    // (a counted word's form only some languages have, "<key>#few", once any language's words have it)
    for k in pending.sorted() where !served.isEmpty && (served.values.allSatisfy { $0.contains(k) } || k.contains("#") && served.values.contains { $0.contains(k) }) {
      out.append("\(k) is in the vendored core_words.json now: delete its placeholder in CirclesModel.pendingWords")
    }
    if pack.isEmpty { out.append("the vendored words.json has no languages: is it still read?") }
    if served.isEmpty { out.append("the vendored core_words.json has no languages: is it still read?") }
    for k in fallbacks.sorted() {
      // vendored: in every language of either file (the language pack's, or desk-core's)
      let lacking = pack.keys.sorted().filter { pack[$0]?.contains(k) != true }
      let inServed = !served.isEmpty && served.values.allSatisfy { $0.contains(k) }
      if lacking.isEmpty || inServed {
        out.append("\(k) is in the vendored words now: delete the fallback in LocalWords.fallbacks")
      } else {
        out.append("\(k) is not in the vendored words.json yet (\(lacking.joined(separator: ", "))): re-vendor once fd-core adds it, then delete the fallback")
      }
    }
    for k in localKeys.subtracting(fallbacks).subtracting(localPending).sorted() {
      for lang in pack.keys.sorted() where pack[lang]?.contains(k) != true {
        out.append("\(k) is read by a screen but is not in the vendored words.json (\(lang))")
      }
    }
    for k in servedKeys.subtracting(pending).sorted() {
      for lang in served.keys.sorted() where served[lang]?.contains(k) != true {
        out.append("\(k) is read by a screen but desk-core does not send it (core_words.json, \(lang))")
      }
    }
    for k in countedKeys.sorted() {
      for lang in served.keys.sorted() {
        // each form from desk-core, or from a placeholder the app holds until it sends it (CirclesModel.pendingWords)
        let lacking = Plural.forms(lang).filter { served[lang]?.contains("\(k)#\($0)") != true && !pending.contains("\(k)#\($0)") }
        if !lacking.isEmpty {
          out.append("\(k) is read with a count but desk-core does not send its \(lacking.map { "#" + $0 }.joined(separator: ", ")) (core_words.json, \(lang))")
        }
      }
    }
    for lang in served.keys.sorted() where servedLangs[lang] != lang {
      out.append("desk-core's \(lang) words name their language as \(servedLangs[lang] ?? "nothing") (core_words.json \"lang\")")
    }
    return out
  }

  // MARK: the app's own data

  static func keysByLanguage(_ file: String, under: String? = nil) throws -> [String: Set<String>] {
    try languages(file, under: under).compactMapValues { $0.object.map { Set($0.keys) } }
  }

  static func languages(_ file: String, under: String? = nil) throws -> [String: Value] {
    var v = try Value.parse(json: Data(contentsOf: root.appendingPathComponent("Tests/CirclesCoreTests/Vectors/\(file)")))
    if let under { v = v[under] ?? .null }
    return v.object ?? [:]
  }

  /// The circles files: the screens, and the model they read through.
  static let dirs = ["Sources/SuslikUI", "Sources/Suslik", "iOS/App", "Sources/SuslikKit/Circles"]

  /// The keys the screens read, from each source: `word("k")` asks desk-core; `local("k")` and `w("k")` (the
  /// screens' name for the model's LocalWords) the language pack.
  static func screenKeys() throws -> (local: Set<String>, served: Set<String>, counted: Set<String>) {
    // simple word boundaries: under Unicode's, "model.word" is one word and has none before "word"
    let served = try Regex(#"\bword\("([A-Za-z_.]+)"\)"#).wordBoundaryKind(.simple)
    let counted = try Regex(#"\bword\("([A-Za-z_.]+)", n:"#).wordBoundaryKind(.simple)
    // a count passed as `count("…", n)` (asksLine's name for word(_:n:))
    let countedArg = try Regex(#"\bcount\("([A-Za-z_.]+)","#).wordBoundaryKind(.simple)
    let local = try Regex(#"(?:\blocal|\bw)\("([A-Za-z_.]+)""#).wordBoundaryKind(.simple)
    var l = Set<String>(), s = Set<String>(), c = Set<String>()
    for dir in Self.dirs {
      for case let f as URL in FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)!
      where f.pathExtension == "swift" {
        let text = try String(contentsOf: f, encoding: .utf8)
        // only the files that read circles' words (another screen's `w(` is not LocalWords)
        guard text.contains("CirclesModel") || text.contains("LocalWords") else { continue }
        for m in text.matches(of: served) { s.insert(String(m.output[1].substring ?? "")) }
        for m in text.matches(of: counted) { c.insert(String(m.output[1].substring ?? "")) }
        for m in text.matches(of: countedArg) { c.insert(String(m.output[1].substring ?? "")) }
        for m in text.matches(of: local) { l.insert(String(m.output[1].substring ?? "")) }
      }
    }
    return (l, s, c)
  }

  @Test func everyWordAScreenReadsIsVendoredInEveryLanguage() throws {
    let keys = try Self.screenKeys()
    #expect(keys.local.count > 10 && keys.served.count > 30 && keys.counted.count >= 4,
            "the scan found \(keys.local.count), \(keys.served.count) and \(keys.counted.count) keys: is it still reading the screens?")
    let served = try Self.languages("core_words.json")
    let found = Self.problems(pack: try Self.keysByLanguage("words.json", under: "langs"), served: try Self.keysByLanguage("core_words.json"),
                              localKeys: keys.local, servedKeys: keys.served, countedKeys: keys.counted,
                              servedLangs: served.compactMapValues { $0["lang"]?.string }, fallbacks: Set(LocalWords.fallbacks.keys),
                              pending: Set(CirclesModel.pendingWords.keys).subtracting(CirclesModel.olderServerWords),
                              localPending: Set(LocalWords.pending.keys))
    Self.check(found)
  }

  /// The words the app holds for a server too old to send them (CirclesModel.olderServerWords) are desk-core's own,
  /// word for word, in every language: the app says what a newer server would.
  @Test func theWordsHeldForAnOlderServerAreDeskCores() throws {
    let served = try Self.languages("core_words.json")
    #expect(!CirclesModel.olderServerWords.isEmpty)
    for k in CirclesModel.olderServerWords.sorted() {
      for lang in served.keys.sorted() {
        #expect(CirclesModel.pendingWords[k]?[lang] == served[lang]?[k]?.string, "\(k) (\(lang)): \(CirclesModel.pendingWords[k]?[lang] ?? "none")")
      }
    }
  }

  /// A count goes into a word only through the plural reader (`word(_:n:)`): a screen that fills {n} itself would
  /// read a form desk-core does not send, or the wrong one.
  @Test func noScreenFillsACountByHand() throws {
    var found: [String] = []
    for dir in Self.dirs {
      for case let f as URL in FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)!
      where f.pathExtension == "swift" {
        for (n, line) in try String(contentsOf: f, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        where line.contains(#"of: "{n}""#) || line.contains(#""n": String("#) {
          found.append("\(f.lastPathComponent):\(n + 1)")
        }
      }
    }
    #expect(found.isEmpty, "fill a count through word(_:n:): \(found)")
  }

  /// What reads a word with a placeholder fills it there, and a `line` desk-core sends is read through ServerLine, which
  /// shows none with a placeholder left: no "{time}" reaches a screen.
  @Test func everyPlaceholderIsFilledWhereItsWordIsRead() throws {
    var found: [String] = [], filled = 0
    let served = try #require(try Self.languages("core_words.json")["en"]?.object).merging(CirclesModel.pendingWords.mapValues { .text($0["en"] ?? "") }) { a, _ in a }
    let pack = try #require(try Self.languages("words.json", under: "langs")["en"]?.object)
    func holes(_ t: String?) -> [String] { (t ?? "").matches(of: /\{([a-z][a-z0-9_]*)\}/).map { String($0.output.1) } }
    let call = try Regex(#"(\blocal|\bw|\bword)\("([A-Za-z_.]+)"(, n:)?"#).wordBoundaryKind(.simple)
    for dir in Self.dirs {
      for case let f as URL in FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)!
      where f.pathExtension == "swift" && !["DemoCoreWordsData.swift", "ServerLine.swift"].contains(f.lastPathComponent) {
        let text = try String(contentsOf: f, encoding: .utf8)
        guard text.contains("CirclesModel") || text.contains("LocalWords") || text.contains("AskCard") else { continue }
        for m in text.matches(of: call) {
          let fn = m.output[1].substring ?? "", key = String(m.output[2].substring ?? ""), counted = m.output[3].substring != nil
          let words = fn == "word" ? served : pack
          let need = holes(words[key]?.string ?? words["\(key)#other"]?.string).filter { !(counted && $0 == "n") }
          let near = text[m.range.lowerBound...].prefix(260)
          for h in need {
            filled += 1
            if !near.contains("\"\(h)\"") && !near.contains("{\(h)}") && !near.contains("ServerLine") && !text[..<m.range.lowerBound].suffix(30).contains("ServerLine.filled(") {
              found.append("\(f.lastPathComponent): \(key) is read without its {\(h)}")
            }
          }
        }
        if text.contains("CirclesModel") || text.contains("AskCard"), text.contains(#"["line"]?.string"#) { found.append("\(f.lastPathComponent) reads a line around ServerLine") }
      }
    }
    #expect(filled >= 12, "the scan found \(filled) placeholders: is it still reading the screens?")
    Self.check(found)
  }

  /// The guard's one assertion: no problem.
  static func check(_ found: [String]) {
    #expect(verdict(found) == nil, "\(verdict(found) ?? "")")
  }
  /// What the guard says: nil when nothing is wrong, else every problem, one a line.
  static func verdict(_ found: [String]) -> String? { found.isEmpty ? nil : found.joined(separator: "\n") }

  // MARK: the check itself, on fixtures

  static let pack = ["en": Set(["a", "b"]), "ru": Set(["a", "b"])]
  static let served = ["en": Set(["title.x"]), "ru": Set(["title.x"])]
  static let langs = ["en": "en", "ru": "ru"]

  @Test func aMissingWordWithAFallbackFailsAndIsNamed() {
    let p = Self.problems(pack: Self.pack, served: Self.served, localKeys: ["a", "label.new"], servedKeys: ["title.x"], servedLangs: Self.langs,
                          fallbacks: ["label.new"])
    #expect(p == ["label.new is not in the vendored words.json yet (en, ru): re-vendor once fd-core adds it, then delete the fallback"])
  }

  @Test func aFallbackTheFileHasSaysDeleteIt() {
    let p = Self.problems(pack: Self.pack, served: Self.served, localKeys: ["a", "b"], servedKeys: [], servedLangs: Self.langs, fallbacks: ["b"])
    #expect(p.count == 1 && p.first?.contains("b is in the vendored words now: delete the fallback") == true, "\(p)")
    // desk-core's file counts too
    let q = Self.problems(pack: Self.pack, served: Self.served, localKeys: [], servedKeys: [], servedLangs: Self.langs, fallbacks: ["title.x"])
    #expect(q.count == 1 && q.first?.contains("title.x is in the vendored words now: delete the fallback") == true, "\(q)")
  }

  @Test func aWordMissingInOneLanguageIsNamed() {
    let pack = ["en": Set(["a", "c"]), "ru": Set(["a"])]
    let served = ["en": Set(["title.x", "title.y"]), "ru": Set(["title.x"])]
    let p = Self.problems(pack: pack, served: served, localKeys: ["c"], servedKeys: ["title.y"], servedLangs: Self.langs, fallbacks: [])
    #expect(p == ["c is read by a screen but is not in the vendored words.json (ru)",
                  "title.y is read by a screen but desk-core does not send it (core_words.json, ru)"])
  }

  @Test func aCountedWordNeedsEveryFormOfEachLanguage() {
    let served = ["en": Set(["k#one", "k#other"]), "ru": Set(["k#one", "k#few", "k#other"])]
    let p = Self.problems(pack: Self.pack, served: served, localKeys: [], servedKeys: [], countedKeys: ["k"], servedLangs: Self.langs, fallbacks: [])
    #expect(p == ["k is read with a count but desk-core does not send its #many (core_words.json, ru)"])
    let bare = ["en": Set(["k"]), "ru": Set(["k"])]
    #expect(Self.problems(pack: Self.pack, served: bare, localKeys: [], servedKeys: [], countedKeys: ["k"], servedLangs: Self.langs, fallbacks: []).count == 2)
    #expect(Self.problems(pack: Self.pack, served: bare, localKeys: [], servedKeys: ["k"], servedLangs: Self.langs, fallbacks: []).isEmpty)
  }

  @Test func wordsThatDoNotNameTheirLanguageFail() {
    let p = Self.problems(pack: Self.pack, served: Self.served, localKeys: [], servedKeys: ["title.x"], servedLangs: ["en": "en"], fallbacks: [])
    #expect(p == [#"desk-core's ru words name their language as nothing (core_words.json "lang")"#])
  }

  @Test func nothingReadFails() {
    #expect(Self.problems(pack: [:], served: [:], localKeys: [], servedKeys: [], fallbacks: []).count == 2)
  }

  @Test func theCheckFailsOnAProblem() {
    // (not withKnownIssue: CI's test count reads only the runs that end ✔ or ✘)
    #expect(Self.verdict(["label.new is not in the vendored words.json yet", "b"]) == "label.new is not in the vendored words.json yet\nb")
    #expect(Self.verdict([]) == nil)
  }

  /// A desk-core word with a placeholder (CirclesModel.pendingWords) is not yet missing; once core_words.json has it,
  /// the placeholder must go.
  @Test func aPendingWordIsFineUntilDeskCoreSendsIt() {
    #expect(Self.problems(pack: Self.pack, served: Self.served, localKeys: [], servedKeys: ["title.x", "asker.new"], servedLangs: Self.langs,
                          fallbacks: [], pending: ["asker.new"]).isEmpty)
    let sent = ["en": Set(["title.x", "asker.new"]), "ru": Set(["title.x", "asker.new"])]
    #expect(Self.problems(pack: Self.pack, served: sent, localKeys: [], servedKeys: ["asker.new"], servedLangs: Self.langs, fallbacks: [],
                          pending: ["asker.new"]) == ["asker.new is in the vendored core_words.json now: delete its placeholder in CirclesModel.pendingWords"])
    // a counted one: its forms held until desk-core sends them; each goes once any language's words have it
    let forms: Set<String> = ["n.x#one", "n.x#other", "n.x#few", "n.x#many"]
    #expect(Self.problems(pack: Self.pack, served: Self.served, localKeys: [], servedKeys: [], countedKeys: ["n.x"], servedLangs: Self.langs,
                          fallbacks: [], pending: forms).isEmpty)
    #expect(Self.problems(pack: Self.pack, served: Self.served, localKeys: [], servedKeys: [], countedKeys: ["n.x"], servedLangs: Self.langs,
                          fallbacks: [], pending: ["n.x#one", "n.x#other"]) == ["n.x is read with a count but desk-core does not send its #few, #many (core_words.json, ru)"])
    let few = ["en": Self.served["en"] ?? [], "ru": (Self.served["ru"] ?? []).union(["n.x#few"])]
    #expect(Self.problems(pack: Self.pack, served: few, localKeys: [], servedKeys: [], countedKeys: ["n.x"], servedLangs: Self.langs,
                          fallbacks: [], pending: forms) == ["n.x#few is in the vendored core_words.json now: delete its placeholder in CirclesModel.pendingWords"])
    // the same for an app-local word the pack does not have yet
    #expect(Self.problems(pack: Self.pack, served: Self.served, localKeys: ["a", "clock.x"], servedKeys: [], servedLangs: Self.langs, fallbacks: [],
                          localPending: ["clock.x"]).isEmpty)
    let packed = ["en": Set(["a", "b", "clock.x"]), "ru": Set(["a", "b", "clock.x"])]
    #expect(Self.problems(pack: packed, served: Self.served, localKeys: ["clock.x"], servedKeys: [], servedLangs: Self.langs, fallbacks: [],
                          localPending: ["clock.x"]) == ["clock.x is in the vendored words.json now: delete it from LocalWords.pending"])
    // without the placeholder it is a missing word, as before
    #expect(Self.problems(pack: Self.pack, served: Self.served, localKeys: [], servedKeys: ["asker.new"], servedLangs: Self.langs, fallbacks: []).count == 2)
  }

  @Test func aCleanSetSaysNothing() {
    #expect(Self.problems(pack: Self.pack, served: Self.served, localKeys: ["a", "b"], servedKeys: ["title.x"], servedLangs: Self.langs,
                         fallbacks: []).isEmpty)
  }

  // MARK: the preview's label

  /// The card's owner-language preview is the same answer rendered in his language from the same values (bound by
  /// preview_sha256, spec §15): "In your language". "Machine translation" is desk-llm's translation of the question,
  /// only inside someone else's words, and only when there is one.
  @Test func thePreviewIsInYourLanguageAndOnlyTheirWordsSayMachineTranslation() throws {
    var all = ""
    for dir in ["Sources/SuslikUI", "Sources/Suslik", "iOS/App"] {
      for case let f as URL in FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)!
      where f.pathExtension == "swift" { all += try String(contentsOf: f, encoding: .utf8) + "\n" }
    }
    let lines = all.split(separator: "\n").map(String.init)
    #expect(!lines.contains { $0.contains("\"card.translation\"") }, "card.translation is the old, wrong label for both")
    let machine = lines.filter { $0.contains("\"label.machineTranslation\"") }
    // the card's question, and the same question over an answer he is about to confirm
    #expect(machine.count == 2 && machine.allSatisfy { $0.contains("TheirWords(") && $0.contains("translationLabel:") }, "\(machine)")
    let src = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    let preview = try #require(src.range(of: "if let preview, preview != text {").map { String(src[$0.upperBound...].prefix(400)) })
    #expect(preview.contains("\"label.inYourLanguage\"") && !preview.contains("label.machineTranslation"), "\(preview)")
    // TheirWords draws its label only beside a translation that exists
    let their = try #require(src.range(of: "struct TheirWords").map { String(src[$0.upperBound...].prefix(900)) })
    let loop = try #require(their.range(of: "ForEach(Array(translations.enumerated())"))
    let label = try #require(their.range(of: "Text(translationLabel)"))
    #expect(loop.upperBound < label.lowerBound)
    #expect(their.components(separatedBy: "translationLabel").count == 3, "declared once, drawn once")
  }

  /// The circles screens say a moment as the rest of the app does ("8 Dec, 13:25", the year only when it is another
  /// one): through When's relative forms, never its always-with-the-year ones, and never a formatter of their own
  /// (TimeFormatGuardTests holds that for every screen).
  @Test func circlesScreensSayDatesAsTheAppDoes() throws {
    var found: [String] = []
    for file in ["Sources/SuslikUI/AsksViews.swift", "Sources/SuslikUI/CirclesViews.swift", "Sources/SuslikUI/GenesisViews.swift",
                 "Sources/Suslik/Sections/AsksView.swift", "iOS/App/CirclesScreens.swift"] {
      let text = try String(contentsOf: root.appendingPathComponent(file), encoding: .utf8)
      for (n, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()
      where line.contains("When.dateTime(") || line.contains("When.date(") || line.contains(".formatted(") {
        found.append("\(file):\(n + 1)")
      }
    }
    #expect(found.isEmpty, "say it with When.dayAndTime, .monthDay, .time or .weekdayDay: \(found)")
  }
}
