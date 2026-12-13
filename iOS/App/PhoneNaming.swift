import SwiftUI
import SuslikKit
import SuslikUI

// feature: meetings.voice_naming_progress
// iOS only: the iPhone's voice changes, app-wide (the Mac keeps them in its Sections model with its windows' state):
// SuslikKit's NamingActivity and which progress sheet is open, for the meeting pages and Voices to Name.
@MainActor @Observable
final class PhoneNaming {
  let activity: NamingActivity
  var sheet: NamingSheetTarget?

  init(backend: any NamingBackend, demo: Bool) {
    activity = NamingActivity(backend: backend, defaults: demo ? nil : .standard)
    // A naming still running when the app quit (or started on another device) shows its progress from the start.
    Task { [activity] in await activity.adopt() }
  }

  /// A change as a pick starts it: on its row at once, then its progress sheet once the picker has gone.
  func start(_ request: NamingRequest, label: String, optimistic: String) {
    let id = activity.start(request, label: label, optimistic: optimistic)
    Task {
      try? await Task.sleep(nanoseconds: 450_000_000)
      if activity.job(id) != nil { sheet = NamingSheetTarget(id: id) }
    }
  }
}
