import Foundation
import Testing
@testable import SuslikKit

/// An error on screen is plain words (PlainReason), and server text never breaks a sentence in two (PlainText).
/// The words themselves are guarded by scripts/check_plain_words.py.
@Suite struct PlainWordsTests {
  @Test func aStatusCodeIsNeverTheMessage() {
    for code in [400, 401, 403, 404, 409, 413, 429, 500, 502, 503, 504, 418] {
      let words = PlainReason.status(code)
      #expect(!words.contains("\(code)") && !words.contains("HTTP"), "\(code): \(words)")
      #expect(words.hasSuffix("."))
    }
    #expect(PlainReason.status(502) == "Your server is restarting or busy. Try again in a minute.")
  }

  @Test func noAnswerSaysWhy() {
    #expect(PlainReason.of(URLError(.notConnectedToInternet)) == "No internet connection.")
    #expect(PlainReason.of(URLError(.cannotConnectToHost)) == "Can't reach your server right now.")
    #expect(PlainReason.of(NSError(domain: NSURLErrorDomain, code: NSURLErrorCannotFindHost)) == "Can't reach your server right now.")
    #expect(PlainReason.of(URLError(.serverCertificateUntrusted)) == "The secure connection to your server failed.")
  }

  @Test func theServersOwnWordsStay() {
    #expect(PlainReason.of(GatewayError(status: 400, message: "That day is in the future.")) == "That day is in the future.")
  }

  @Test func aSystemMessageBecomesPlain() {
    struct Odd: LocalizedError { var errorDescription: String? { "The operation couldn’t be completed. (Foo.BarError error 3.)" } }
    struct Fine: LocalizedError { var errorDescription: String? { "The file is empty." } }
    #expect(PlainReason.of(Odd()) == "Something went wrong. Try again.")
    #expect(PlainReason.of(Fine()) == "The file is empty.")
    #expect(PlainReason.technical("ended with status 1") && PlainReason.technical("HTTP 503") && PlainReason.technical("DecodingError"))
    #expect(!PlainReason.technical("Try again in 30 seconds."))
  }

  @Test func aLineBreakInsideASentenceGoes() {
    #expect(PlainText.flow("Telegram feeds five times a\nday, newest first.") == "Telegram feeds five times a day, newest first.")
    #expect(PlainText.flow("First.\nSecond.") == "First.\nSecond.")
    #expect(PlainText.flow("One\n\nTwo") == "One\n\nTwo")
    #expect(PlainText.flow("Left out:\n- groups\n- bots") == "Left out:\n- groups\n- bots")
    #expect(PlainText.flow("No break") == "No break")
    #expect(PlainText.flow("A wrapped  \n  line") == "A wrapped line")
  }
}
