import SwiftUI
import SuslikKit

// feature: notes
/// The owner's vault: Today's daily note, the folders (open them in place, as in Notes), the recently read, search.
struct NotesList: View {
  @Bindable var sections: Sections
  @State private var search = ""
  @State private var results: [NoteRow]?
  @State private var root: NoteListing?
  @State private var today: NoteRow?
  @State private var todayEntries: Int?
  @State private var error: String?
  @FocusState private var searchFocused: Bool

  var body: some View {
    List(selection: Binding<String?>(get: { selectionTag }, set: { pick($0) })) {
      if let results, !search.isEmpty {
        ForEach(results) { n in NoteRowView(note: n, snippet: true).tag(n.path) }
      } else {
        if let today {
          Label {
            HStack {
              Text("Today")
              Spacer()
              Text(todayLine).font(.caption).foregroundStyle(.secondary)
            }
          } icon: { Image(systemName: "sun.max") }
          .tag(today.path)
        }
        if let root, !root.folders.isEmpty || !root.notes.isEmpty {
          Section("Folders") {
            ForEach(root.folders) { f in FolderNode(sections: sections, folder: f) }
            ForEach(root.notes) { n in Label(n.title, systemImage: "doc.text").tag(n.path) }
          }
        }
        if !sections.recent.isEmpty {
          Section("Recent") {
            ForEach(sections.recent) { n in NoteRowView(note: n).tag(NotesList.recentTag + n.path) }
          }
        }
      }
    }
    .listStyle(.sidebar)
    .overlay {
      if let error, root == nil {
        ContentUnavailableView("Can't open the notes", systemImage: "note.text", description: Text(error))
      } else if results?.isEmpty == true, !search.isEmpty {
        ContentUnavailableView.search(text: search)
      } else if root == nil {
        ProgressView()
      }
    }
    .searchable(text: $search, placement: .sidebar, prompt: "Search Notes")
    .searchFocused($searchFocused)
    .onReceive(NotificationCenter.default.publisher(for: .suslikSearch)) { _ in searchFocused = true }
    .task(id: search) {
      guard !search.trimmingCharacters(in: .whitespaces).isEmpty else { results = nil; return }
      try? await Task.sleep(nanoseconds: 250_000_000)
      guard !Task.isCancelled else { return }
      results = (try? await sections.backend.searchNotes(search)) ?? []
    }
    .task { await load() }
  }

  /// A note under Recent is also in its folder: the two rows had one tag, and both were drawn selected (and the list
  /// once drew Recent's row twice without its header: Looks run 43967703110, 30-note, dark at 900). Recent's rows have
  /// their own tags; the row he clicked is the one selected.
  static let recentTag = "recent:"
  @State private var pickedInRecent: String?

  private var selectionTag: String? {
    guard let p = sections.notePath else { return nil }
    return pickedInRecent == p ? NotesList.recentTag + p : p
  }

  private func pick(_ tag: String?) {
    guard let tag else { return }
    let fromRecent = tag.hasPrefix(NotesList.recentTag)
    let path = fromRecent ? String(tag.dropFirst(NotesList.recentTag.count)) : tag
    pickedInRecent = fromRecent ? path : nil
    sections.openNote(path, fromLink: false)
  }

  private var todayLine: String {
    let d = Date().formatted(.dateTime.month(.abbreviated).day())
    guard let n = todayEntries else { return d }
    return "\(d) · " + String(localized: "\(n) entries")
  }

  private func load() async {
    do {
      root = try await sections.backend.notes(dir: nil)
      error = nil
    } catch { self.error = Sections.message(error); return }
    today = try? await sections.backend.dailyNote()
    if sections.notePath == nil { sections.notePath = today?.path ?? sections.recent.first?.path }
    if let t = today, let n = try? await sections.backend.note(path: t.path) { todayEntries = NoteMarkdown.entries(n.markdown) }
  }
}

/// A folder of the vault, opened in place: its subfolders and notes are fetched when it opens.
private struct FolderNode: View {
  let sections: Sections
  let folder: NoteFolder
  @State private var open = false
  @State private var listing: NoteListing?
  @State private var loading = false

  var body: some View {
    DisclosureGroup(isExpanded: $open) {
      if let listing {
        ForEach(listing.folders) { f in FolderNode(sections: sections, folder: f) }
        ForEach(listing.notes) { n in
          Label(n.title, systemImage: n.dir.hasPrefix("Daily") ? "calendar" : n.personId != nil ? "person.crop.circle" : "doc.text").lineLimit(1).tag(n.path)
        }
      } else if loading {
        ProgressView().controlSize(.small)
      }
    } label: {
      Label(folder.name, systemImage: "folder").badge(folder.count)
    }
    // Fetched whenever it is open, however it came to be: by a click, or by itself because the note being read is in
    // it. (A task keyed on `open` did not start again for a folder opened as it appeared: its spinner turned for good.
    // Looks run 43953860867, 30-note, the Projects folder.)
    .onChange(of: open, initial: true) { _, isOpen in if isOpen { load() } }
    .onAppear {
      if let p = sections.notePath, p.hasPrefix(folder.path + "/") { open = true; load() }
    }
  }

  private func load() {
    guard listing == nil, !loading else { return }
    loading = true
    Task {
      listing = try? await sections.backend.notes(dir: folder.path)
      loading = false
    }
  }
}

struct NoteRowView: View {
  let note: NoteRow
  var snippet = false
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(note.title).lineLimit(1)
      if snippet, let s = note.snippet {
        Text(highlighted(s)).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      } else {
        Text([note.place, note.mtime > 0 ? Dates.short(note.mtime) : ""].filter { !$0.isEmpty }.joined(separator: " · "))
          .font(.caption).foregroundStyle(.secondary).lineLimit(1)
      }
    }
    .padding(.vertical, 1)
  }

  /// The search's «hits» in bold.
  private func highlighted(_ s: String) -> AttributedString {
    var out = AttributedString()
    var bold = false
    var chunk = ""
    func flush() {
      var a = AttributedString(chunk)
      if bold { a.inlinePresentationIntent = .stronglyEmphasized; a.foregroundColor = .primary }
      out += a; chunk = ""
    }
    for c in s {
      if c == "«" { flush(); bold = true } else if c == "»" { flush(); bold = false } else { chunk.append(c) }
    }
    flush()
    return out
  }
}

/// A note, drawn from its Markdown: [[links]] open the notes they name right here (Back returns), chips lead to the
/// person or the meeting it is about, and "Linked from" lists the notes that point here.
struct NotePage: View {
  @Bindable var sections: Sections
  let path: String
  @State private var note: Note?
  @State private var error: String?
  @State private var lastMeeting: Recording?
  @State private var meetingCount = 0

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        if let n = note {
          if !sections.noteBack.isEmpty {
            Button { if let p = sections.noteBack.popLast() { sections.notePath = p } } label: {
              Label("Back", systemImage: "chevron.left")
            }
            .buttonStyle(.borderless)
            .keyboardShortcut("[", modifiers: .command)
          }
          Text(n.title).font(.largeTitle.weight(.bold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          Text(meta(n)).font(.callout).foregroundStyle(.secondary)
          chips(n)
          MarkdownView(text: n.rendered)
          if !n.backlinks.isEmpty {
            Divider().padding(.top, 8)
            InspectorSection("Linked from") {
              ForEach(n.backlinks) { b in
                Button { sections.openNote(b.path, fromLink: true) } label: {
                  Label { NoteRowView(note: b) } icon: { Image(systemName: "arrow.turn.up.left").foregroundStyle(Color.accentColor) }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
              }
            }
          }
        } else if let error {
          ContentUnavailableView("Can't open this note", systemImage: "note.text", description: Text(error)).frame(maxWidth: .infinity)
        } else {
          ProgressView().frame(maxWidth: .infinity)
        }
      }
      .padding(.horizontal, 32).padding(.vertical, 24)
      .frame(maxWidth: 780, alignment: .leading)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    // Wiki-links open the note here; other suslik:// links go to their section.
    .environment(\.openURL, OpenURLAction { url in
      guard let l = SuslikLink(url) else { return .systemAction }
      if case .note(let p) = l { sections.openNote(p, fromLink: true) } else { NotificationCenter.default.post(name: .suslikShow, object: l.showTarget) }
      return .handled
    })
    .navigationTitle(note?.title ?? "Notes")
    .task(id: path) { await load() }
  }

  private func meta(_ n: Note) -> String {
    var parts: [String] = []
    if n.mtime > 0 { parts.append(String(localized: "Updated \(Date(timeIntervalSince1970: n.mtime).formatted(.dateTime.month(.abbreviated).day()))")) }
    if meetingCount > 0 { parts.append(String(localized: "\(meetingCount) meetings")) }
    if !n.folder.isEmpty { parts.append(n.folder.replacingOccurrences(of: "/", with: " / ")) }
    return parts.joined(separator: " · ")
  }

  @ViewBuilder private func chips(_ n: Note) -> some View {
    if n.personId != nil || n.meetingId != nil {
      HStack(spacing: 8) {
        if let p = n.personId {
          Button { NotificationCenter.default.post(name: .suslikShow, object: "person:\(p)") } label: { Label("Person Page", systemImage: "person.crop.circle") }
          if let m = lastMeeting {
            Button { NotificationCenter.default.post(name: .suslikShow, object: "meeting:\(m.id)") } label: {
              Label("Last Meeting · \(When.short(m.start))", systemImage: "waveform")
            }
          }
        } else if let m = n.meetingId {
          Button { NotificationCenter.default.post(name: .suslikShow, object: "meeting:\(m)") } label: { Label("Meeting", systemImage: "waveform") }
        }
      }
      .buttonStyle(.bordered).buttonBorderShape(.capsule).controlSize(.small)
    }
  }

  private func load() async {
    note = nil; error = nil; lastMeeting = nil; meetingCount = 0
    do {
      let n = try await sections.backend.note(path: path)
      note = n
      sections.noteOpened(n)
      if let p = n.personId {
        let recs = ((try? await sections.backend.recordings(person: p)) ?? []).filter(\.done)
        meetingCount = recs.count
        lastMeeting = recs.max { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
      }
    } catch { self.error = Sections.message(error) }
  }
}
