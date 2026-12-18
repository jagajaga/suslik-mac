import Foundation
import Testing

@testable import CirclesCore

/// A word with a count picks its form by the CLDR plural category of that count, in the language the words name.
@Suite struct PluralTests {
  static let counts = [0, 1, 2, 5, 11, 21, 22, 25]

  @Test func englishIsOneOnlyForOne() {
    #expect(Self.counts.map { Plural.category($0, lang: "en") } == ["other", "one", "other", "other", "other", "other", "other", "other"])
  }

  @Test func russianIsOneFewOrManyByTheLastDigits() {
    #expect(Self.counts.map { Plural.category($0, lang: "ru") } == ["many", "one", "few", "many", "many", "one", "few", "many"])
    #expect([12, 13, 14, 111, 112, 101, 102].map { Plural.category($0, lang: "ru") } == ["many", "many", "many", "many", "many", "one", "few"])
  }

  /// fd-core's own table (frontdesk/plural_vectors.json, vendored with the words): {lang: {"n": form}}.
  @Test func everyFormIsTheServersForm() throws {
    let v = try Value.parse(json: Data(contentsOf: V.dir.appending(path: "plural_vectors.json")))
    let langs = try #require(v.object)
    #expect(Set(langs.keys) == ["en", "ru"])
    var seen = 0
    for (lang, table) in langs {
      for (n, form) in try #require(table.object) {
        #expect(Plural.category(try #require(Int(n)), lang: lang) == form.string, "\(lang) \(n)")
        seen += 1
      }
    }
    #expect(seen >= 30)
  }

  @Test func wordsInAnUnknownLanguageOrNamingNoneReadOther() {
    #expect(Plural.category(1, lang: "xx") == "other" && Plural.category(1, lang: nil) == "other")
    #expect(!Plural.knows(nil) && !Plural.knows("xx") && Plural.knows("en") && Plural.knows("ru"))
    let w = ["k#one": "{n} answer", "k#other": "{n} answers"]
    #expect(Plural.word(w, "k", n: 1) == "1 answers")
  }

  @Test func theReaderPicksTheFormInTheWordsOwnLanguageAndFillsN() {
    let en = ["lang": "en", "k#one": "{n} answer", "k#other": "{n} answers"]
    #expect([0, 1, 2].map { Plural.word(en, "k", n: $0) } == ["0 answers", "1 answer", "2 answers"])
    let ru = ["lang": "ru", "k#one": "{n} ответ", "k#few": "{n} ответа", "k#many": "{n} ответов", "k#other": "{n} ответа"]
    #expect([1, 2, 5, 21, 22, 25].map { Plural.word(ru, "k", n: $0) }
            == ["1 ответ", "2 ответа", "5 ответов", "21 ответ", "22 ответа", "25 ответов"])
    #expect(Plural.word(["lang": "en", "k": "{n} bare"], "k", n: 2) == "")
  }
}
