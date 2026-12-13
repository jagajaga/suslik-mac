import Foundation
import Observation

/// The upload speed test (meetings.speedtest), as the Android app's Settings ▸ Meetings ▸ Test upload speed has it: Meeting
/// Sync signs a link to its speed test page for a day, and the page opens in the browser, which sends test data (nothing
/// is stored) the way the app uploads recordings and shows each request's size, time, speed and protocol. Run where
/// uploads are slow, and once more on Wi-Fi, it tells a slow network from a slow app.
public struct SpeedTestLink: Hashable, Sendable {
  /// The page, under the gateway's /api/v1/meetings/speedtest with its signed key.
  public var url: URL
  /// Until when the link works (the server's `expires`), when it said.
  public var expires: Date?
  public init(url: URL, expires: Date? = nil) { self.url = url; self.expires = expires }

  /// The link from the server's answer `{"url": ..., "expires": epoch}`: nil unless it is a web page's address.
  static func parse(_ j: J) -> SpeedTestLink? {
    guard let s = j["url"].str, let url = URL(string: s), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
          url.host != nil else { return nil }
    return SpeedTestLink(url: url, expires: j["expires"].double.map { Date(timeIntervalSince1970: $0) })
  }
}

public extension SectionsBackend {
  /// A day-long link to the server's upload speed test page (POST /api/v1/meetings/v1/speedtest/link).
  func speedTestLink() async throws -> SpeedTestLink {
    let j = try J.parse(try await sectionsData("POST", "api/v1/meetings/v1/speedtest/link", query: [], body: JSONBody.data([:])))
    guard let link = SpeedTestLink.parse(j) else { throw GatewayError(status: 502, message: String(localized: "Your server didn't give a speed test link.")) }
    return link
  }
}

/// Test Upload Speed, pressed: asks for the link, then opens it; meanwhile it says it is opening, and a failure is said
/// in plain words. One per screen that offers it (the Mac's Meetings, the iPhone's Meetings tab).
@MainActor @Observable
public final class UploadSpeedTest {
  /// Asking the server for the link.
  public private(set) var opening = false
  /// Why the last try did not open the page, in plain words; nil when it did (or after it was read).
  public var problem: String?

  public init() {}

  /// Asks [backend] for the link and hands it to [open] (the browser); a press while it is asking does nothing.
  public func start(_ backend: SectionsBackend, open: @escaping @MainActor (URL) -> Void) {
    guard !opening else { return }
    opening = true
    problem = nil
    Task {
      do {
        let link = try await backend.speedTestLink()
        opening = false
        open(link.url)
      } catch {
        opening = false
        problem = PlainReason.of(error)
      }
    }
  }
}
