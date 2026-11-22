import Foundation
import Testing
@testable import SuslikKit

/// No default server: the sign-in form takes what is typed, and the update feed is the signed-in server's appcast.
@Suite struct ServerAddressTests {
  @Test func normalizesWhatIsTyped() {
    #expect(ServerAddress.normalize("https://suslik.example.com") == "https://suslik.example.com")
    #expect(ServerAddress.normalize("  suslik.example.com/ \n") == "https://suslik.example.com")
    #expect(ServerAddress.normalize("HTTPS://suslik.example.com/secure/suslik-app//") == "https://suslik.example.com/secure/suslik-app")
    #expect(ServerAddress.normalize("http://192.168.1.5:8080") == "http://192.168.1.5:8080")
    for bad in ["", "   ", "https://", "ftp://suslik.example.com", "https://suslik.example.com/?a=1", "https://x.example.com/#f",
                "javascript:alert(1)"] {
      #expect(ServerAddress.normalize(bad) == nil, "\(bad)")
    }
  }

  @Test func theFeedIsTheServersAppcast() {
    #expect(ServerAddress.feedURL(server: "https://suslik.example.com/secure/suslik-app")
            == "https://suslik.example.com/secure/suslik-app/app/mac/appcast.xml")
    #expect(ServerAddress.feedURL(server: "https://suslik.example.com/") == "https://suslik.example.com/app/mac/appcast.xml")
    #expect(ServerAddress.feedURL(server: "") == nil)
  }

  /// The session GatewayClient.login saves has its base without the trailing slash: what the old build's SUFeedURL
  /// was made from ($SUSLIK_SERVER/app/mac/appcast.xml), so an updated install checks the same feed.
  @Test func anInstallFromBeforeKeepsItsServerAndFeed() throws {
    let d = try #require(UserDefaults(suiteName: "ServerAddressTests-\(UUID().uuidString)"))
    #expect(SessionStore.lastServer(in: d) == nil)   // a fresh install: nothing to prefill, no feed
    let server = GatewayClient(server: "https://suslik.example.com/secure/suslik-app/", token: nil).base.absoluteString
    // What the old build saved (no lastServer key yet).
    d.set(["server": server, "owner": "A", "bot": "B"], forKey: SessionStore.metaKey)
    #expect(SessionStore.lastServer(in: d) == "https://suslik.example.com/secure/suslik-app")
    #expect(SessionStore.lastServer(in: d).flatMap(ServerAddress.feedURL)
            == "https://suslik.example.com/secure/suslik-app/app/mac/appcast.xml")
    // Signing out keeps it as the last server: the form is prefilled and updates keep coming from it.
    SessionStore.forgetMeta(in: d)
    #expect(d.dictionary(forKey: SessionStore.metaKey) == nil)
    #expect(SessionStore.lastServer(in: d) == "https://suslik.example.com/secure/suslik-app")
  }
}
