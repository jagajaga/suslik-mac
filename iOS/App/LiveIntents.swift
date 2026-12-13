import AppIntents

// feature: live.control
// Start and stop Live from the system: App Intents in the app itself, which Shortcuts, Siri, Spotlight, the Action
// Button and Control Center's Shortcut control can run. Start opens Suslik on its Live screen (Meetings) and starts
// listening to the room; Stop ends the meeting, which is then saved as Stop on the screen does. A Control Center
// control of its own needs a widget extension with its own App ID and signing (made by hand, scripts/ios-signing.py).

/// Start Live: Suslik opens on the meeting in the room and starts listening.
nonisolated struct StartLiveIntent: AppIntent {
  static let title: LocalizedStringResource = "Start Live"
  static let openAppWhenRun: Bool = true

  @MainActor
  func perform() async throws -> some IntentResult {
    PhoneLive.shared.requestStart()
    return .result()
  }
}

/// Stop Live: the meeting in the room ends and is saved.
nonisolated struct StopLiveIntent: AppIntent {
  static let title: LocalizedStringResource = "Stop Live"

  @MainActor
  func perform() async throws -> some IntentResult {
    PhoneLive.shared.stop()
    return .result()
  }
}

/// Both, offered by themselves in Shortcuts, Spotlight and Siri.
nonisolated struct SuslikShortcuts: AppShortcutsProvider {
  static var appShortcuts: [AppShortcut] {
    AppShortcut(intent: StartLiveIntent(), phrases: ["Start Live in \(.applicationName)", "Listen to the room with \(.applicationName)"],
                shortTitle: "Start Live", systemImageName: "waveform")
    AppShortcut(intent: StopLiveIntent(), phrases: ["Stop Live in \(.applicationName)"],
                shortTitle: "Stop Live", systemImageName: "stop.circle")
  }
}
