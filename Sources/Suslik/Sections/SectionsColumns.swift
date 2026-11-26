import SwiftUI
import SuslikKit

/// The sections in the sidebar, one item each (Inbox with its unread count, as Mail's mailboxes).
struct SectionPlaces: View {
  @Environment(Sections.self) private var sections: Sections?

  var body: some View {
    Section("Suslik") {
      // Graphs only where the server has them for this account (the owner). feature: graphs
      ForEach(SectionPlace.allCases.filter { $0 != .graphs || sections?.graphs.available == true }, id: \.self) { s in
        FolderRow(title: s.title, icon: s.icon, emoji: nil, unread: count(s), busy: busy(s), probe: "sidebar \(s.rawValue)")
          .tag(Place.section(s))
      }
    }
  }

  /// Inbox: its unread notifications. Memory: what needs a look (a paused import, a missing key, a stale source), drawn
  /// as the inbox's count is. feature: memory.page
  private func count(_ s: SectionPlace) -> Int {
    switch s {
    case .inbox: sections?.inboxUnread ?? 0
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
        Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(1).contrastProbe(probe.map { "\($0) summary" })
      }
    } icon: { Image(systemName: icon) }
    .badge(count)
    .padding(.vertical, 2)
  }
}
