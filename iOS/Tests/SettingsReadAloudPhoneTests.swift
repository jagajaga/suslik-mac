import Foundation
import Testing
import SuslikKit
@testable import Suslik
@testable import SuslikUI

/// Settings ▸ Read Aloud on the iPhone: the Mac's page, shared.
@MainActor @Suite struct SettingsReadAloudPhoneTests {
  // feature: settings.read_aloud, settings
  /// The page has its row and its link, and the demo lists voices to hear.
  @Test func readAloudPageAndItsVoices() async throws {
    #expect(SettingsRequest(page: "read-aloud").settingsPage == .readAloud)
    let m = PhoneModel()
    m.openDemo()
    let info = try await m.store!.backend.ttsInfo()
    #expect(!info.voices.isEmpty)
    #expect(!(try await m.store!.backend.ttsPreview(voice: info.voices[0].id)).isEmpty)
  }
}
