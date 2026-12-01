import SwiftUI
import SuslikKit
import SuslikUI

// feature: notes
// iOS only: the vault in an iOS list, folder by folder (the Mac's NotesList is a sidebar with folders opened in place
// beside the note). The data, the search and the note's Markdown are SuslikKit's, the same as the Mac's.
struct NotesScreen: View {
  let store: Store
  @State private var root: NoteListing?
  @State private var today: NoteRow?
  @State private var todayEntries: Int?
  @State private var problem: String?
  @State private var search = ""
  @State private var results: [NoteRow]?

  var body: some View {
    List {
      if let results, !search.isEmpty {
        ForEach(results) { n in NavigationLink(value: NoteTarget.vault(n.path)) { NoteResultRow(note: n) } }
      } else {
        if let today {
          Section {
            NavigationLink(value: NoteTarget.vault(today.path)) {
              LabeledContent { Text(todayLine) } label: { Label("Today", systemImage: "sun.max") }
            }
          }
        }
        if let root, !root.folders.isEmpty || !root.notes.isEmpty {
          Section("Folders") { NoteListingRows(listing: root) }
        }
      }
    }
    .overlay {
      if let problem, root == nil {
        ContentUnavailableView("Can't Open the Notes", systemImage: "doc.text", description: Text(problem))
      } else if results?.isEmpty == true, !search.isEmpty {
        ContentUnavailableView.search(text: search)
      } else if root == nil {
        ProgressView()
      } else if root?.folders.isEmpty == true, root?.notes.isEmpty == true, today == nil {
        ContentUnavailableView("No Notes Yet", systemImage: "doc.text", description: Text("Notes Suslik keeps for you show here."))
      }
    }
    .searchable(text: $search, prompt: "Search Notes")
    .task(id: search) {
      guard !search.trimmingCharacters(in: .whitespaces).isEmpty else { results = nil; return }
      try? await Task.sleep(for: .milliseconds(250))
      guard !Task.isCancelled else { return }
      results = (try? await store.backend.searchNotes(search)) ?? []
    }
    .navigationTitle("Notes")
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await load() }
    .task { if root == nil { await load() } }
  }

  private var todayLine: String {
    let d = Date().formatted(.dateTime.month(.abbreviated).day())
    guard let n = todayEntries else { return d }
    return "\(d) · " + String(localized: "\(n) entries")
  }

  private func load() async {
    do {
      root = try await store.backend.notes(dir: nil)
      today = try? await store.backend.dailyNote()
      problem = nil
    } catch {
      problem = (error as? GatewayError)?.message ?? error.localizedDescription
    }
    if let t = today, let n = try? await store.backend.note(path: t.path) { todayEntries = NoteMarkdown.entries(n.markdown) }
  }
}

// iOS only: a folder's subfolders, then its notes, as iOS list rows that push (the Mac's open in place).
private struct NoteListingRows: View {
  let listing: NoteListing
  var body: some View {
    ForEach(listing.folders) { f in
      NavigationLink(value: f) { Label(f.name, systemImage: "folder").badge(f.count) }
    }
    ForEach(listing.notes) { n in
      NavigationLink(value: NoteTarget.vault(n.path)) { Label(n.title, systemImage: NoteResultRow.symbol(n)).lineLimit(1) }
    }
  }
}

// iOS only: one folder of the vault on its own screen (the Mac opens folders in place in its sidebar).
struct NoteFolderScreen: View {
  let store: Store
  let folder: NoteFolder
  @State private var listing: NoteListing?
  @State private var problem: String?

  var body: some View {
    List { if let listing { NoteListingRows(listing: listing) } }
      .overlay {
        if let problem, listing == nil { ContentUnavailableView(folder.name, systemImage: "folder", description: Text(problem)) }
        else if listing == nil { ProgressView() }
      }
      .navigationTitle(folder.name)
      .navigationBarTitleDisplayMode(.inline)
      .refreshable { await load() }
      .task { if listing == nil { await load() } }
  }

  private func load() async {
    do { listing = try await store.backend.notes(dir: folder.path); problem = nil }
    catch { problem = (error as? GatewayError)?.message ?? error.localizedDescription }
  }
}

// iOS only: a search hit or a "Linked from" row: the note's name, where it is, the matched words in bold.
private struct NoteResultRow: View {
  let note: NoteRow
  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Label(note.title, systemImage: Self.symbol(note)).lineLimit(1)
      if let s = note.snippet, !s.isEmpty {
        Text(Markdown.inline(s.replacingOccurrences(of: "«", with: "**").replacingOccurrences(of: "»", with: "**")))
          .font(.subheadline).foregroundStyle(.secondary).lineLimit(2)
      } else {
        Text(note.place).font(.subheadline).foregroundStyle(.secondary).lineLimit(1)
      }
    }
  }

  static func symbol(_ n: NoteRow) -> String {
    n.dir.hasPrefix("Daily") ? "calendar" : n.personId != nil ? "person.crop.circle" : "doc.text"
  }
}

// feature: notes
// iOS only: one note in SwiftUI (the Mac's note page is AppKit's text view for its selection): its Markdown with tables
// (PhoneMarkdown, as a bot reply), wiki-links that open the linked note here, "Linked from", and Open in… (the share
// sheet with the note as a Markdown file, for Obsidian, Files or any editor).
struct NoteScreen: View {
  let store: Store
  let target: NoteTarget
  /// A note a wiki-link in this one opens.
  let open: (NoteTarget) -> Void
  @State private var note: Note?
  @State private var file: URL?
  @State private var problem: String?

  var body: some View {
    ScrollView {
      if let note {
        VStack(alignment: .leading, spacing: 14) {
          VStack(alignment: .leading, spacing: 4) {
            Text(note.title).font(.title2.bold()).fixedSize(horizontal: false, vertical: true)
            Text(meta(note)).font(.footnote).foregroundStyle(.secondary)
          }
          if note.kind == .text {
            Text(note.markdown).font(.system(.footnote, design: .monospaced)).textSelection(.enabled)
              .fixedSize(horizontal: false, vertical: true)
          } else {
            PhoneMarkdown(text: note.rendered)
          }
          if !note.backlinks.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
              Text("Linked from").font(.headline)
              ForEach(note.backlinks) { b in
                Button { open(.vault(b.path)) } label: {
                  HStack {
                    NoteResultRow(note: b)
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                  }
                  .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
              }
            }
            .padding(.top, 8)
          }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    }
    .overlay {
      if let problem, note == nil { ContentUnavailableView("Can't Open This Note", systemImage: "doc.text", description: Text(problem)) }
      else if note == nil { ProgressView() }
    }
    .environment(\.openURL, OpenURLAction { url in
      if case .note(let p)? = SuslikLink(url) { open(.vault(p)); return .handled }
      Platform.open(url)
      return .handled
    })
    .toolbar {
      if let file {
        ToolbarItem(placement: .primaryAction) {
          ShareLink(item: file) { Label("Open in…", systemImage: "square.and.arrow.up") }
        }
      }
    }
    .navigationTitle(note?.title ?? target.fileName)
    .navigationBarTitleDisplayMode(.inline)
    .refreshable { await load() }
    .task { if note == nil { await load() } }
  }

  private func meta(_ n: Note) -> String {
    let place = n.folder.isEmpty ? String(localized: "Notes") : n.folder.replacingOccurrences(of: "/", with: " / ")
    guard n.mtime > 0 else { return place }
    return place + " · " + Date(timeIntervalSince1970: n.mtime).formatted(.relative(presentation: .named))
  }

  private func load() async {
    do {
      let n = try await store.backend.note(target)
      note = n; problem = nil
      file = Self.write(n)
    } catch {
      switch NoteFailure.of(error, target: target) {
      case .fileGone(let name): problem = String(localized: "\(name) is no longer there.")
      default: problem = (error as? GatewayError)?.message ?? error.localizedDescription
      }
    }
  }

  /// The note as a Markdown file for Open in…: its own name, in a folder of this app's caches.
  static func write(_ n: Note) -> URL? {
    guard n.kind != .file else { return nil }
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("notes-open", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let base = (n.path.split(separator: "/").last.map(String.init) ?? n.title).replacingOccurrences(of: ":", with: "-")
    let name = base.contains(".") ? base : base + ".md"
    let url = dir.appendingPathComponent(name)
    do { try Data(n.markdown.utf8).write(to: url, options: .atomic) } catch { return nil }
    return url
  }
}

/// A note a link opened from outside the Notes place (a reply, the Inbox): the note viewer in a sheet.
struct NoteRequest: Identifiable, Hashable {
  let target: NoteTarget
  var id: String { target.path }
}

// iOS only: the note viewer over the chat a link was tapped in, with its own stack for the wiki-links it follows.
struct NoteSheet: View {
  let store: Store
  let request: NoteRequest
  @State private var path: [NoteTarget] = []
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    NavigationStack(path: $path) {
      NoteScreen(store: store, target: request.target) { path.append($0) }
        .navigationDestination(for: NoteTarget.self) { t in NoteScreen(store: store, target: t) { path.append($0) } }
        .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
    }
  }
}
