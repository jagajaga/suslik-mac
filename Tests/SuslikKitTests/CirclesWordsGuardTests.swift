import CirclesCore
import Foundation
import Testing

// feature: asks.list
// Every word a circles screen reads is in a vendored words file, in every language the file has: desk-core's
// (frontdesk/core_words.json, `word("…")`) or the language pack's app-local words (frontdesk/vectors/words.json,
// `local("…")`, `w("…")`). A word the app holds itself until the pack has it (LocalWords.fallbacks) fails here on
// its own, so the PR cannot ship green with a local string: re-vendor once the pack has it, then delete the fallback.

private let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

@Suite struct CirclesWordsGuardTests {
  /// What is wrong, as one line each (none: all is well).
  /// [pack]: the language pack's keys by language; [served]: desk-core's keys by language; [localKeys], [servedKeys]:
  /// the keys the screens read from each; [fallbacks]: the keys the app holds itself for now.
  static func problems(pack: [String: Set<String>], served: [String: Set<String>], localKeys: Set<String>, servedKeys: Set<String>,
                       fallbacks: Set<String>) -> [String] {
    var out: [String] = []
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
    for k in localKeys.subtracting(fallbacks).sorted() {
      for lang in pack.keys.sorted() where pack[lang]?.contains(k) != true {
        out.append("\(k) is read by a screen but is not in the vendored words.json (\(lang))")
      }
    }
    for k in servedKeys.sorted() {
      for lang in served.keys.sorted() where served[lang]?.contains(k) != true {
        out.append("\(k) is read by a screen but desk-core does not send it (core_words.json, \(lang))")
      }
    }
    return out
  }

  // MARK: the app's own data

  static func keysByLanguage(_ file: String, under: String? = nil) throws -> [String: Set<String>] {
    var v = try Value.parse(json: Data(contentsOf: root.appendingPathComponent("Tests/CirclesCoreTests/Vectors/\(file)")))
    if let under { v = v[under] ?? .null }
    return (v.object ?? [:]).compactMapValues { $0.object.map { Set($0.keys) } }
  }

  /// The keys the screens read, from each source: `word("k")` asks desk-core; `local("k")` and `w("k")` (the
  /// screens' name for the model's LocalWords) the language pack.
  static func screenKeys() throws -> (local: Set<String>, served: Set<String>) {
    // simple word boundaries: under Unicode's, "model.word" is one word and has none before "word"
    let served = try Regex(#"\bword\("([A-Za-z_.]+)""#).wordBoundaryKind(.simple)
    let local = try Regex(#"(?:\blocal|\bw)\("([A-Za-z_.]+)""#).wordBoundaryKind(.simple)
    var l = Set<String>(), s = Set<String>()
    for dir in ["Sources/SuslikUI", "Sources/Suslik", "iOS/App"] {
      for case let f as URL in FileManager.default.enumerator(at: root.appendingPathComponent(dir), includingPropertiesForKeys: nil)!
      where f.pathExtension == "swift" {
        let text = try String(contentsOf: f, encoding: .utf8)
        // only the files that read circles' words (another screen's `w(` is not LocalWords)
        guard text.contains("CirclesModel") || text.contains("LocalWords") else { continue }
        for m in text.matches(of: served) { s.insert(String(m.output[1].substring ?? "")) }
        for m in text.matches(of: local) { l.insert(String(m.output[1].substring ?? "")) }
      }
    }
    return (l, s)
  }

  @Test func everyWordAScreenReadsIsVendoredInEveryLanguage() throws {
    let keys = try Self.screenKeys()
    #expect(keys.local.count > 10 && keys.served.count > 30, "the scan found \(keys.local.count) and \(keys.served.count) keys: is it still reading the screens?")
    let found = Self.problems(pack: try Self.keysByLanguage("words.json", under: "langs"), served: try Self.keysByLanguage("core_words.json"),
                              localKeys: keys.local, servedKeys: keys.served, fallbacks: Set(LocalWords.fallbacks.keys))
    Self.check(found)
  }

  /// The guard's one assertion: no problem.
  static func check(_ found: [String]) {
    #expect(found.isEmpty, "\(found.joined(separator: "\n"))")
  }

  // MARK: the check itself, on fixtures

  static let pack = ["en": Set(["a", "b"]), "ru": Set(["a", "b"])]
  static let served = ["en": Set(["title.x"]), "ru": Set(["title.x"])]

  @Test func aMissingWordWithAFallbackFailsAndIsNamed() {
    let p = Self.problems(pack: Self.pack, served: Self.served, localKeys: ["a", "label.new"], servedKeys: ["title.x"], fallbacks: ["label.new"])
    #expect(p == ["label.new is not in the vendored words.json yet (en, ru): re-vendor once fd-core adds it, then delete the fallback"])
  }

  @Test func aFallbackTheFileHasSaysDeleteIt() {
    let p = Self.problems(pack: Self.pack, served: Self.served, localKeys: ["a", "b"], servedKeys: [], fallbacks: ["b"])
    #expect(p.count == 1 && p.first?.contains("b is in the vendored words now: delete the fallback") == true, "\(p)")
    // desk-core's file counts too
    let q = Self.problems(pack: Self.pack, served: Self.served, localKeys: [], servedKeys: [], fallbacks: ["title.x"])
    #expect(q.count == 1 && q.first?.contains("title.x is in the vendored words now: delete the fallback") == true, "\(q)")
  }

  @Test func aWordMissingInOneLanguageIsNamed() {
    let pack = ["en": Set(["a", "c"]), "ru": Set(["a"])]
    let served = ["en": Set(["title.x", "title.y"]), "ru": Set(["title.x"])]
    let p = Self.problems(pack: pack, served: served, localKeys: ["c"], servedKeys: ["title.y"], fallbacks: [])
    #expect(p == ["c is read by a screen but is not in the vendored words.json (ru)",
                  "title.y is read by a screen but desk-core does not send it (core_words.json, ru)"])
  }

  @Test func nothingReadFails() {
    #expect(Self.problems(pack: [:], served: [:], localKeys: [], servedKeys: [], fallbacks: []).count == 2)
  }

  @Test func theCheckFailsOnAProblem() {
    withKnownIssue("a problem must fail the guard") { Self.check(["label.new is not in the vendored words.json yet"]) }
    Self.check([])
  }

  @Test func aCleanSetSaysNothing() {
    #expect(Self.problems(pack: Self.pack, served: Self.served, localKeys: ["a", "b"], servedKeys: ["title.x"], fallbacks: []).isEmpty)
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
    #expect(machine.count == 1 && machine.allSatisfy { $0.contains("TheirWords(") && $0.contains("translationLabel:") }, "\(machine)")
    let src = try String(contentsOf: root.appendingPathComponent("Sources/SuslikUI/AsksViews.swift"), encoding: .utf8)
    let preview = try #require(src.range(of: "if let p = card.preview").map { String(src[$0.upperBound...].prefix(400)) })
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
