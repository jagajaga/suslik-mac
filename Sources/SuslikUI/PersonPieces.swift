import Foundation
import SuslikKit

// feature: people.person
public extension PersonDossier {
  /// Under a fact: its sources' titles and days ("Weekly sync, Oct 22 · Mail «Offsite»"); empty without sources.
  func citation(_ item: Item) -> String {
    item.sources.compactMap { source($0).map { s in [s.title, s.date.map { When.isoDay($0) }].compactMap { $0 }.joined(separator: ", ") } }
      .joined(separator: " · ")
  }
}

/// A person page's tabs (the Mac's segmented control, the iPhone's): what Суслик knows, then where they come up.
public enum PersonTab: String, CaseIterable, Identifiable, Sendable {
  case overview, meetings, chats, notes
  public var id: String { rawValue }
  public var title: String {
    switch self {
    case .overview: String(localized: "Overview")
    case .meetings: String(localized: "Meetings")
    case .chats: String(localized: "Chats")
    case .notes: String(localized: "Notes")
    }
  }
}
