import SwiftUI
import SuslikKit
import SuslikUI

// feature: meetings.voice_naming_progress
// The shared naming views (SuslikUI/NamingUI.swift) as the Mac's pages use them: the app-wide activity and the
// progress sheet are the Sections', and a similar voice or its meeting opens through the Mac's show requests.

extension NamingBanners {
  init(sections: Sections, jobs: [NamingJob]) {
    self.init(naming: sections.naming, jobs: jobs) { sections.namingSheet = NamingSheetTarget(id: $0) }
  }
}

extension View {
  /// The progress sheet, for the change picked on this page (its banner, a row's step, or right after a pick).
  func namingProgress(_ sections: Sections) -> some View {
    namingProgress(sections.naming, sheet: Binding(get: { sections.namingSheet }, set: { sections.namingSheet = $0 })) { target in
      NotificationCenter.default.post(name: .suslikShow, object: target)
    }
  }
}

// feature: people.voices.to_name
extension VoicesToName {
  /// People ▸ Voices to Name on the Mac: the Sections' voices, activity and progress sheet.
  init(sections: Sections) {
    self.init(voices: sections.unknownVoices, naming: sections.naming, backend: sections.backend,
              sheet: Binding(get: { sections.namingSheet }, set: { sections.namingSheet = $0 }),
              open: { NotificationCenter.default.post(name: .suslikShow, object: $0) },
              reload: { await sections.loadPeople(force: true) })
  }
}
