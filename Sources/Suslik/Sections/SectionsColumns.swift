import SwiftUI
import SuslikKit

/// The sections in the sidebar, one item each (Inbox with its unread count, as Mail's mailboxes).
struct SectionPlaces: View {
  @Environment(Sections.self) private var sections: Sections?

  var body: some View {
    Section("Suslik") {
      // Graphs only where the server has them for this account (the owner). feature: graphs
      ForEach(SectionPlace.allCases.filter { $0 != .graphs || sections?.graphs.available == true }, id: \.self) { s in
        FolderRow(title: s.title, icon: s.icon, emoji: nil, unread: s == .inbox ? sections?.inboxUnread ?? 0 : 0, busy: busy(s)).tag(Place.section(s))
      }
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
    }
  }
}
