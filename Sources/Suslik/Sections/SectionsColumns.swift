import SwiftUI
import SuslikKit
import SuslikUI

/// The sections in the sidebar, one item each (Inbox with its unread count, as Mail's mailboxes).
struct SectionPlaces: View {
  @Environment(Sections.self) private var sections: Sections?

  var body: some View {
    Section("Suslik") {
      // Graphs only where the server has them for this account (the owner). feature: graphs
      // Asks only where the server has circles (feature: asks.list).
      ForEach(SectionPlace.allCases.filter { ($0 != .graphs || sections?.graphs.available == true) && ($0 != .asks || sections?.store.circles.available == true) },
              id: \.self) { s in
        FolderRow(title: s == .asks ? sections?.store.circles.asksTitle ?? s.title : s.title, icon: s.icon, emoji: nil, unread: count(s), busy: busy(s), probe: "sidebar \(s.rawValue)")
          .tag(Place.section(s))
      }
    }
  }

  /// Inbox: its unread notifications. Memory: what needs a look (a paused import, a missing key, a stale source), drawn
  /// as the inbox's count is. feature: memory.page
  private func count(_ s: SectionPlace) -> Int {
    switch s {
    case .inbox: sections?.inboxUnread ?? 0
    case .asks: sections?.store.circles.asksBadge ?? 0
    case .memory: sections?.memoryOverview.badge ?? 0
    default: 0
    }
  }

  /// Voices being named, wherever the owner is: Meetings for a meeting's speaker, People for a voice from Voices to
  /// Name. feature: meetings.voice_naming_progress
  private func busy(_ s: SectionPlace) -> String? {
    guard let running = sections?.naming.running, !running.isEmpty else { return nil }
    let here = running.filter { s == .meetings ? $0.recording != nil : s == .people ? $0.recording == nil : false }
    guard let first = here.first else { return nil }
    return NamingText.activity(here) + " · " + NamingText.step(first)
  }
}

/// A section's list column.
struct SectionContent: View {
  let place: SectionPlace
  @Bindable var sections: Sections

  var body: some View {
    switch place {
    case .inbox: InboxList(sections: sections)
    case .asks: AsksList(sections: sections)
    case .meetings: MeetingsList(sections: sections)
    case .people: PeopleList(sections: sections)
    case .graphs: GraphsList(sections: sections)
    case .memory: MemoryList(sections: sections)
    case .notes: NotesList(sections: sections)
    case .map: PlacesList(sections: sections)
    }
  }
}

/// A section's detail column: the item picked in its list.
struct SectionDetail: View {
  let place: SectionPlace
  @Bindable var sections: Sections

  var body: some View {
    switch place {
    case .inbox:
      if sections.inbox.filter({ sections.inboxChosen.contains($0.id) }).count > 1 {
        InboxSelection(sections: sections, ids: sections.inboxChosen)
      } else if let id = sections.inboxSelection, let item = sections.inbox.first(where: { $0.id == id }) {
        InboxDetail(sections: sections, item: item).id(id)
      } else {
        ContentUnavailableView("Inbox", systemImage: "tray", description: Text("Pick a notification to read it."))
      }
    case .meetings:
      if sections.meetingSelection.count > 1 {
        MeetingsSelection(sections: sections, ids: sections.meetingSelection)
      } else if let id = sections.meetingSelection.first {
        RecordingPage(sections: sections, id: id).id(id)
      } else {
        ContentUnavailableView("Meetings", systemImage: "waveform", description: Text("Pick a meeting, or ⌘-click several to ask Суслик about them."))
      }
    case .people:
      if sections.personSelection == "voices" {
        VoicesToName(sections: sections)
      } else if let id = sections.personSelection {
        PersonPage(sections: sections, id: id).id(id)
      } else {
        ContentUnavailableView("People", systemImage: "person.2", description: Text("Pick a person to see what Суслик knows about them."))
      }
    case .notes:
      if let t = sections.noteTarget {
        NotePage(sections: sections, target: t).id(t)
      } else {
        ContentUnavailableView("Notes", systemImage: "note.text", description: Text("Pick a note from your vault."))
      }
    case .asks:
      AsksDetail(sections: sections)
    case .map:
      MeetingsMap(sections: sections)
    case .graphs:
      GraphsDetail(sections: sections)
    case .memory:
      MemoryPage(sections: sections)
    }
  }
}

/// A row of a section's list that names one of its views: its symbol, its name and a line on what it shows now, and a
/// count when something there needs a look (Graphs' views, Memory's parts: one look for both).
struct SectionListRow: View {
  let title: String
  let summary: String
  let icon: String
  var count = 0
  /// Its words' name in `--captures` (TextContrast), when they are measured.
  var probe: String? = nil

  var body: some View {
    Label {
      VStack(alignment: .leading, spacing: 1) {
        Text(title).lineLimit(1).contrastProbe(probe.map { "\($0) title" })
        Self.summaryText(summary).contrastProbe(probe.map { "\($0) summary" })
      }
    } icon: { Image(systemName: icon) }
    .badge(count)
    .padding(.vertical, 2)
  }

  /// The row's line, up to `summaryLines` lines: a count is never cut (the Russian Asks line, "6 вопросов ждут вас ·
  /// Нужен ваш ответ: 2 · Проверить: 1 · Задержано: 2", ended "Заде…" in two lines at 1180, 15 Dec 2026).
  static func summaryText(_ summary: String) -> some View {
    Text(wrapsBetweenParts(summary)).font(.caption).foregroundStyle(.secondary).lineLimit(summaryLines)
      .fixedSize(horizontal: false, vertical: true)
  }
  /// One line for each part of the longest line a row has (the Asks row: waiting, your own answer, to review, held).
  static let summaryLines = 4

  /// A "·"-separated line of short parts wraps only after a "·": each part's own spaces no-break, so a count stays with
  /// its label ("Нужен ваш ответ: 2") and no line starts with a "·". A line of one part (a sentence) wraps as it is.
  nonisolated static func wrapsBetweenParts(_ line: String) -> String {
    let parts = line.components(separatedBy: " · ")
    guard parts.count > 1 else { return line }
    return parts.map { $0.replacingOccurrences(of: " ", with: "\u{00A0}") }.joined(separator: "\u{00A0}· ")
  }
}

/// A detail page that scrolls from the top of its column, where the window's floating toolbar sits over it. What scrolls
/// up is gone behind the toolbar's band, with a short fade just below it, instead of showing beside and through the
/// toolbar's glass ("Sources: Telegram, WhatsApp, a…" half visible left of the toolbar on Memory, 2026-11-26; a fade
/// inside the band still left a note's path faint beside the pills). At rest nothing is faded: the fade ends inside the
/// pages' top padding. Every such page is one (DetailScrollGuardTests).
struct DetailScroll<Content: View>: View {
  /// A page whose header pins at the band (Graphs ▸ Meetings' axis, its labels a little into it): the fade runs above
  /// it, inside the band, so the header stays whole; the rows go under the header's own background.
  var pinnedHeader = false
  @ViewBuilder let content: Content
  /// The toolbar's band over the column: the scroll view's top safe-area inset.
  @State private var band: CGFloat = 0

  /// How far the fade runs (inside the pages' top padding, 20 to 24 points).
  static var fade: CGFloat { 12 }

  var body: some View {
    ScrollView { content }
      .onGeometryChange(for: CGFloat.self) { $0.safeAreaInsets.top } action: { band = $0 }
      .mask {
        VStack(spacing: 0) {
          // A pinned header sits a little into the band (its months' labels): the fade ends above them.
          Color.clear.frame(height: max(0, pinnedHeader ? band - 28 : band))
          LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: Self.fade)
          Color.black
        }
        .ignoresSafeArea()
      }
  }
}
