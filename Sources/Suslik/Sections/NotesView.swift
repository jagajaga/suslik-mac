import AppKit
import SwiftUI
import SuslikKit
import SuslikUI
import UniformTypeIdentifiers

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
/// person or the meeting it is about, and "Linked from" lists the notes that point here. A document of the assistant's
/// workspace is drawn the same way, labelled as such and without the vault's parts; one that is a file (a PDF, a
/// picture) shows its name and size and opens with the Mac's app for it (feature: notes).
struct NotePage: View {
  @Bindable var sections: Sections
  let target: NoteTarget
  @State private var note: Note?
  @State private var error: String?
  @State private var failure: NoteFailure?
  @State private var lastMeeting: Recording?
  @State private var meetingCount = 0

  init(sections: Sections, target: NoteTarget) { self.sections = sections; self.target = target }
  init(sections: Sections, path: String) { self.init(sections: sections, target: .vault(path)) }

  var body: some View {
    DetailScroll {
      VStack(alignment: .leading, spacing: 14) {
        if !sections.noteBack.isEmpty, note != nil || error != nil {
          Button { if let t = sections.noteBack.popLast() { sections.noteTarget = t } } label: {
            Label("Back", systemImage: "chevron.left")
          }
          .buttonStyle(.borderless)
          .keyboardShortcut("[", modifiers: .command)
        }
        if let n = note {
          Text(n.title).font(.largeTitle.weight(.bold)).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
          ForEach(NotePage.parts(n), id: \.self) { part in
            switch part {
            case .meta: Text(meta(n)).font(.callout).foregroundStyle(.secondary)
            case .workspaceLabel: workspaceLine(n)
            case .chips: chips(n)
            case .body: MarkdownView(text: n.rendered)
            case .file: WorkspaceFileCard(sections: sections, note: n)
            case .backlinks:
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
          }
        } else if let error {
          failed(error)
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
      switch l {
      case .note(let p): sections.openNote(.vault(p), fromLink: true)
      case .workspace(let p): sections.openNote(.workspace(p), fromLink: true)
      default: NotificationCenter.default.post(name: .suslikShow, object: l.showTarget)
      }
      return .handled
    })
    .navigationTitle(note?.title ?? "Notes")
    .task(id: target) { await load() }
  }

  /// The page's parts under the title, in order. A vault note: when it changed, its meetings and folder, the person or
  /// meeting chips, the text, what links here. A workspace document: a small "Assistant workspace" label where the
  /// folder would be, then its text or, for a file, the file; none of the vault's parts.
  enum Part: Hashable { case meta, workspaceLabel, chips, body, file, backlinks }

  static func parts(_ n: Note) -> [Part] {
    if n.isWorkspace { return [.workspaceLabel, n.kind == .file ? .file : .body] }
    var out: [Part] = [.meta]
    if n.personId != nil || n.meetingId != nil { out.append(.chips) }
    out.append(.body)
    if !n.backlinks.isEmpty { out.append(.backlinks) }
    return out
  }

  /// "Assistant workspace · Updated Nov 24": the meta line, where a note says its folder, in its type.
  private func workspaceLine(_ n: Note) -> some View {
    Text(([String(localized: "Assistant workspace")] + [meta(n)].filter { !$0.isEmpty }).joined(separator: " · "))
      .font(.callout).foregroundStyle(.secondary)
  }

  private func meta(_ n: Note) -> String {
    var parts: [String] = []
    if n.mtime > 0 { parts.append(String(localized: "Updated \(Date(timeIntervalSince1970: n.mtime).formatted(.dateTime.month(.abbreviated).day()))")) }
    if meetingCount > 0 { parts.append(String(localized: "\(meetingCount) meetings")) }
    if !n.isWorkspace, !n.folder.isEmpty { parts.append(n.folder.replacingOccurrences(of: "/", with: " / ")) }
    return parts.joined(separator: " · ")
  }

  /// Why it did not open: a workspace file that is gone says so and what to do; the rest as the server put it.
  @ViewBuilder private func failed(_ error: String) -> some View {
    switch failure {
    case .fileGone(let name)?:
      ContentUnavailableView {
        Label("File not found", systemImage: "questionmark.folder")
      } description: {
        Text("\(name) is no longer in the assistant's workspace. Ask Suslik to send it again.")
      }
      .frame(maxWidth: .infinity)
    case .workspaceUnavailable?:
      ContentUnavailableView("Can't open this document", systemImage: "doc.questionmark",
                             description: Text("This server can't open assistant files yet.")).frame(maxWidth: .infinity)
    default:
      ContentUnavailableView("Can't open this note", systemImage: "note.text", description: Text(error)).frame(maxWidth: .infinity)
    }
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
    note = nil; error = nil; failure = nil; lastMeeting = nil; meetingCount = 0
    do {
      let n = try await sections.backend.note(target)
      note = n
      sections.noteOpened(n)
      if !n.isWorkspace, let p = n.personId {
        let recs = ((try? await sections.backend.recordings(person: p)) ?? []).filter(\.done)
        meetingCount = recs.count
        lastMeeting = recs.max { ($0.start ?? .distantPast) < ($1.start ?? .distantPast) }
      }
    } catch {
      failure = NoteFailure.of(error, target: target)
      self.error = Sections.message(error)
    }
  }
}

/// A workspace document that is a file: its icon, name and size, and Open (the Mac's app for it) and Show in Finder
/// (a copy in Downloads), as a chat's file opens (AttachmentsView). Fetched once per page, kept in the app's caches.
struct WorkspaceFileCard: View {
  let sections: Sections
  let note: Note
  @State private var busy = false
  @State private var error: String?

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      // The buttons beside the name while the whole name fits on one line, under it when not (a name is never broken
      // to make room for them).
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 12) {
          info(fits: true)
          Spacer(minLength: 12)
          buttons
        }
        VStack(alignment: .leading, spacing: 10) {
          info(fits: false)
          HStack(spacing: 8) { buttons }.padding(.leading, 52)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(12)
      .background(RoundedRectangle(cornerRadius: 10).fill(Color.primary.opacity(0.05)))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.08)))
      if let error { Text(error).font(.callout).foregroundStyle(.red) }
    }
  }

  private func info(fits: Bool) -> some View {
    HStack(spacing: 12) {
      Image(nsImage: NSWorkspace.shared.icon(for: type)).resizable().frame(width: 40, height: 40)
      VStack(alignment: .leading, spacing: 2) {
        Text(note.name).font(.headline).textSelection(.enabled)
          .lineLimit(fits ? 1 : 3).fixedSize(horizontal: fits, vertical: !fits)
        if let size = note.size {
          Text(ByteCountFormatter.string(fromByteCount: Int64(size), countStyle: .file)).font(.callout).foregroundStyle(.secondary)
        }
      }
    }
  }

  @ViewBuilder private var buttons: some View {
    if busy { ProgressView().controlSize(.small) }
    Button("Show in Finder") { fetch { FileActions.showInFinder([$0]) } }.disabled(busy)
    Button("Open") { fetch { NSWorkspace.shared.open($0) } }.buttonStyle(.borderedProminent).disabled(busy)
  }

  private var type: UTType {
    note.contentType.flatMap { UTType(mimeType: String($0.split(separator: ";")[0])) } ?? UTType(filenameExtension: (note.name as NSString).pathExtension) ?? .data
  }

  private func fetch(_ then: @escaping (URL) -> Void) {
    busy = true; error = nil
    Task {
      defer { busy = false }
      do { then(try await WorkspaceFiles.url(note, backend: sections.backend)) } catch {
        switch NoteFailure.of(error, target: note.target) {
        case .fileGone(let name): self.error = String(localized: "\(name) is no longer in the assistant's workspace. Ask Suslik to send it again.")
        default: self.error = Sections.message(error)
        }
      }
    }
  }
}

/// Workspace files downloaded for Open / Show in Finder: Caches/Suslik/files/workspace-<hash of path and time>/<name>,
/// so a changed file is fetched again and the same one is not.
@MainActor enum WorkspaceFiles {
  static func url(_ note: Note, backend: SectionsBackend) async throws -> URL {
    var h: UInt64 = 0xcbf29ce484222325
    for b in "\(note.path)|\(note.mtime)|\(note.size ?? -1)".utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
    let dest = ComposerFiles.standard.downloaded(fileId: "workspace-" + String(h, radix: 16), name: note.name)
    if FileManager.default.fileExists(atPath: dest.path) { return dest }
    let data = try await backend.workspaceFile(path: note.path)
    try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: dest, options: .atomic)
    return dest
  }
}
