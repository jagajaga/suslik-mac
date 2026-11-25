import Foundation
import Testing
@testable import SuslikKit

@Suite struct SetupAnswersTests {
  static let base = SetupAnswers(ownerName: "Ann Lee", timeZone: "Europe/Berlin", provider: .anthropicKey,
                                 anthropicKey: "sk-ant-1", openaiKey: "sk-2", monthlyLimitUSD: "50")
  @Test func writesTheContractsFile() throws {
    #expect(try Self.base.answersFile(publicName: "suslik.tail1.ts.net") == """
      OWNER_NAME="Ann Lee"
      OWNER_TZ=Europe/Berlin
      AI_PROVIDER=anthropic-key
      ANTHROPIC_API_KEY=sk-ant-1
      AI_MONTHLY_LIMIT_USD=50
      SUSLIK_PUBLIC_NAME=suslik.tail1.ts.net
      SUSLIK_TLS=external
      SUSLIK_HTTP_PORT=8780

      """)
  }
  @Test func writesTheOpenAIFileWithItsKeyOnly() throws {
    var a = Self.base; a.provider = .openaiKey
    #expect(try a.answersFile(publicName: "suslik.tail1.ts.net") == """
      OWNER_NAME="Ann Lee"
      OWNER_TZ=Europe/Berlin
      AI_PROVIDER=openai-key
      OPENAI_API_KEY=sk-2
      AI_MONTHLY_LIMIT_USD=50
      SUSLIK_PUBLIC_NAME=suslik.tail1.ts.net
      SUSLIK_TLS=external
      SUSLIK_HTTP_PORT=8780

      """)
    a.anthropicKey = ""; #expect(a.problems().isEmpty)   // an OpenAI setup never needs an Anthropic key
  }
  @Test func subscriptionsCarryNoKeyAndNoLimit() throws {
    var a = Self.base; a.provider = .claudeSubscription; a.anthropicKey = "ignored"
    let f = try a.answersFile(publicName: "n")
    #expect(!f.contains("ANTHROPIC_API_KEY")); #expect(f.contains("AI_MONTHLY_LIMIT_USD=\n")); #expect(!f.contains("OPENAI_API_KEY"))
  }
  @Test func pastedKeysAreTrimmed() throws {
    var a = Self.base; a.anthropicKey = "  sk-ant-1\n"; a.openaiKey = "\tsk-2 "
    #expect(a.problems().isEmpty); #expect(try a.answersFile(publicName: "n").contains("ANTHROPIC_API_KEY=sk-ant-1\n"))
  }
  @Test func forbiddenCharactersAreRefusedUpFront() {
    for bad in ["sk\"1", "sk$1", "sk\\1", "sk`1", "sk\n1x"] {
      var a = Self.base; a.anthropicKey = bad
      #expect(a.problems() == [.badCharacters(field: "ANTHROPIC_API_KEY")], "\(bad)")
    }
  }
  @Test func needsWhatTheProviderNeeds() {
    var a = Self.base; a.anthropicKey = ""; #expect(a.problems() == [.noKey])
    a = Self.base; a.provider = .openaiKey; a.openaiKey = ""; #expect(a.problems() == [.noKey])
    a = Self.base; a.openaiKey = ""; #expect(a.problems().isEmpty)   // an Anthropic setup never needs an OpenAI key
    a = Self.base; a.monthlyLimitUSD = "fifty"; #expect(a.problems() == [.badLimit])
    a = Self.base; a.timeZone = "Mars/Base"; #expect(a.problems() == [.badTimeZone])
    a = Self.base; a.ownerName = "Lee, Ann"; #expect(a.problems() == [.badCharacters(field: "OWNER_NAME")])
  }
  @Test func refusesToWriteWithProblems() {
    var a = Self.base; a.ownerName = ""
    #expect(throws: (any Error).self) { try a.answersFile(publicName: "n") }
  }
  @Test func fetchTokenIsWrittenLastWhenGiven() throws {
    let f = try Self.base.answersFile(publicName: "n", fetchToken: "tok")
    #expect(f.hasSuffix("SUSLIK_HTTP_PORT=8780\nSUSLIK_FETCH_TOKEN=tok\n"))
  }
  @Test func publicNameAndFetchTokenAreChecked() throws {
    for bad in ["", "  ", "a\"b", "a$b", "a\\b", "a`b", "a\nb"] {
      #expect(throws: SetupAnswers.Invalid(problems: [.badCharacters(field: "SUSLIK_PUBLIC_NAME")]), "\(bad)") {
        try Self.base.answersFile(publicName: bad)
      }
      #expect(throws: SetupAnswers.Invalid(problems: [.badCharacters(field: "SUSLIK_FETCH_TOKEN")]), "\(bad)") {
        try Self.base.answersFile(publicName: "n", fetchToken: bad)
      }
    }
    #expect(try Self.base.answersFile(publicName: " n \n").contains("SUSLIK_PUBLIC_NAME=n\n"))
  }
  @Test func setupCodeIs32BytesOfBase32() {
    #expect(SetupCode.base32(Data("foobar".utf8)) == "MZXW6YTBOI")
    let c = SetupCode.generate()
    #expect(c.count == 52); #expect(c.allSatisfy { "ABCDEFGHIJKLMNOPQRSTUVWXYZ234567".contains($0) }); #expect(c != SetupCode.generate())
  }
}
