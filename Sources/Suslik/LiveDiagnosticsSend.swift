import Foundation
import SuslikKit

// feature: live.diagnostics
/// Live panel ▸ ⋯ ▸ Send Live Diagnostics: the last call's report (LiveDiagnostics: devices, audio processes, taps,
/// buffer counts; no sound, no transcript) goes as a text file to a new chat "Live diagnostics" on his own server, where
/// it is kept with the chat's files. Outside Live/ on purpose: the live code itself writes nothing (LiveNoAudioGuardTests).
enum LiveDiagnosticsSender {
  /// What the panel says afterwards.
  @MainActor static func send(store: Store?) async -> LiveController.DiagnosticsNote {
    let log = LiveDiagnostics.shared
    guard let store, store.session.server != "demo" else { return .init(kind: .failed, text: String(localized: "Diagnostics need your server: they are not sent from the demo.")) }
    guard !log.isEmpty else { return .init(kind: .failed, text: String(localized: "Nothing to send yet: start listening first.")) }
    let stamp = DateFormatter()
    stamp.dateFormat = "yyyyMMdd-HHmmss"
    stamp.locale = Locale(identifier: "en_US_POSIX")
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("live-diagnostics-\(stamp.string(from: Date())).txt")
    do {
      try Data(log.report().utf8).write(to: url, options: .atomic)
      let chat = try await store.backend.createChat(title: "Live diagnostics", folderId: nil)
      store.send(chatId: chat.id, text: "Live diagnostics from Suslik for Mac: sound devices, audio processes and taps of the last call (no sound, no transcript). For the developer; no answer needed.", files: [url])
      // In the chat now; the message itself goes through the outbox, which says in the chat when it has gone.
      return .init(kind: .sent, text: String(localized: "Diagnostics are in the chat “Live diagnostics”: they go to your server with its message, and the chat shows when they have."))
    } catch {
      return .init(kind: .failed, text: String(localized: "Could not send the diagnostics: \(PlainReason.of(error))"))
    }
  }
}
