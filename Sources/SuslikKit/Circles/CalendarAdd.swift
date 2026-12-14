import EventKit
import Foundation

// feature: asks.decide
/// "Add to calendar" (spec §7.7, §15.2): an accepted meeting slot written to this device's own calendar, never to the
/// server's. Write-only access: the app reads nothing there. The title is the language pack's template holding only the
/// slot and the asker's signed display name.
public enum CalendarAdd {
  public enum Outcome: Equatable, Sendable { case added, refused, failed }

  /// The slot's start, as a card carries it (ISO 8601, with its offset or in UTC).
  public static func start(_ s: String) -> Date? {
    let f = ISO8601DateFormatter()
    for o: ISO8601DateFormatter.Options in [[.withInternetDateTime], [.withInternetDateTime, .withFractionalSeconds]] {
      f.formatOptions = o
      if let d = f.date(from: s) { return d }
    }
    return nil
  }

  @MainActor public static func add(title: String, start: Date, minutes: Int, store: EKEventStore = EKEventStore()) async -> Outcome {
    guard (try? await store.requestWriteOnlyAccessToEvents()) == true else { return .refused }
    let e = EKEvent(eventStore: store)
    e.title = title
    e.startDate = start
    e.endDate = start.addingTimeInterval(Double(max(minutes, 15)) * 60)
    e.calendar = store.defaultCalendarForNewEvents
    do { try store.save(e, span: .thisEvent) } catch { return .failed }
    return .added
  }
}
