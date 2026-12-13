import Foundation
import Testing
@testable import SuslikKit

/// A server that answers the speed test's link call with [answer] (nil: refuses it).
private struct SpeedTestServer: SectionsBackend {
  static let refusal = GatewayError(status: 503, message: "Meeting Sync is restarting. Try again in a minute.")
  let answer: String?
  func sectionsData(_ method: String, _ path: String, query: [URLQueryItem], body: Data?) async throws -> Data {
    guard method == "POST", path == "api/v1/meetings/v1/speedtest/link" else { throw GatewayError(status: 404, message: "not found") }
    guard let answer else { throw Self.refusal }
    return Data(answer.utf8)
  }
}

/// What the browser was handed.
@MainActor private final class Opened { var urls: [URL] = [] }

/// Test Upload Speed (Mac and iPhone): the server's day-long link to its speed test page, opened in the browser.
// feature: meetings.speedtest
@MainActor @Suite struct SpeedTestTests {
  private typealias Server = SpeedTestServer

  @Test func theLinkIsTheServersPage() async throws {
    let link = try await Server(answer: #"{"url":"https://gw.example/api/v1/meetings/speedtest?k=1999999999.ab12","expires":1999999999}"#).speedTestLink()
    #expect(link.url.absoluteString == "https://gw.example/api/v1/meetings/speedtest?k=1999999999.ab12")
    #expect(link.expires == Date(timeIntervalSince1970: 1_999_999_999))
  }

  /// Only a web page's address opens: no link, or another scheme, is a failure said in words.
  @Test func anythingButAWebPageIsRefused() async {
    for answer in [#"{}"#, #"{"url":""}"#, #"{"url":"file:///etc/passwd"}"#, #"{"url":"suslik://chats"}"#] {
      await #expect(throws: GatewayError.self) { _ = try await Server(answer: answer).speedTestLink() }
    }
  }

  /// The demo answers with a page of its example server.
  @Test func theDemoAnswers() async throws {
    let link = try await DemoBackend(wordDelay: 0).speedTestLink()
    #expect(link.url.scheme == "https" && link.url.path == "/api/v1/meetings/speedtest")
    #expect(link.url.query?.hasPrefix("k=") == true)
    #expect((link.expires ?? .distantPast) > Date())
  }

  /// Pressed: it says it is opening until the link is in, then hands the page to the browser.
  @Test func opensThePage() async throws {
    let test = UploadSpeedTest()
    let opened = Opened()
    test.start(Server(answer: #"{"url":"https://gw.example/api/v1/meetings/speedtest?k=1.a"}"#)) { opened.urls.append($0) }
    #expect(test.opening)
    for _ in 0..<200 where opened.urls.isEmpty { try await Task.sleep(for: .milliseconds(10)) }
    #expect(opened.urls.map(\.absoluteString) == ["https://gw.example/api/v1/meetings/speedtest?k=1.a"])
    #expect(!test.opening && test.problem == nil)
  }

  /// A server that refuses says why, in its own words, and nothing opens.
  @Test func aFailureIsSaid() async throws {
    let test = UploadSpeedTest()
    let opened = Opened()
    test.start(Server(answer: nil)) { opened.urls.append($0) }
    for _ in 0..<200 where test.opening { try await Task.sleep(for: .milliseconds(10)) }
    #expect(test.problem == PlainReason.of(Server.refusal))
    #expect(opened.urls.isEmpty)
  }
}
