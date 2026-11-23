import AppKit
import QuickLook
import QuickLookThumbnailing
import SwiftUI
import SuslikKit
import UniformTypeIdentifiers

/// Downloaded files, kept in ~/Library/Caches/Suslik/files/<fileId>/<name> so Quick Look, Open, Share and Zip get
/// a real file with its real name. One download per file at a time.
@MainActor
final class FileCache {
  static let shared = FileCache()
  private var inflight: [String: Task<URL, Error>] = [:]
  private let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
    .appendingPathComponent("Suslik/files", isDirectory: true)

  private func path(_ fileId: String, _ name: String) -> URL {
    let safe = name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
    return root.appendingPathComponent(fileId, isDirectory: true).appendingPathComponent(safe.isEmpty ? "file" : safe)
  }

  /// Downloaded already, or a file on this Mac (no request needed).
  func has(fileId: String, name: String) -> Bool {
    if let local = FileCache.local(fileId) { return FileManager.default.fileExists(atPath: local.path) }
    return FileManager.default.fileExists(atPath: path(fileId, name).path)
  }

  /// A file of a message still waiting to be sent ("local:" ids, PendingSend.localMessage): read where it is, as the
  /// server has nothing under that id.
  nonisolated static func local(_ fileId: String) -> URL? {
    Attachment(fileId: fileId).localPath.map { URL(fileURLWithPath: $0) }
  }

  func url(fileId: String, name: String, backend: Backend) async throws -> URL {
    if let local = FileCache.local(fileId) {
      guard FileManager.default.fileExists(atPath: local.path) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: local.path]) }
      return local
    }
    let dest = path(fileId, name)
    if FileManager.default.fileExists(atPath: dest.path) { return dest }
    if let t = inflight[fileId] { return try await t.value }
    let t = Task<URL, Error> {
      var data = try await backend.fileOrTranscript(fileId)
      if data == nil { data = try await backend.fileData(fileId: fileId) }
      try FileManager.default.createDirectory(at: dest.deletingLastPathComponent(), withIntermediateDirectories: true)
      try (data ?? Data()).write(to: dest, options: .atomic)
      return dest
    }
    inflight[fileId] = t
    defer { inflight[fileId] = nil }
    return try await t.value
  }

  func urls(_ files: [FileItem], backend: Backend) async throws -> [URL] {
    var out: [URL] = []
    for f in files { out.append(try await url(fileId: f.fileId, name: f.name, backend: backend)) }
    return out
  }
}

// feature: chat.files
enum FileActions {
  /// Asks where to save, then zips the files there (Finder's own "Compress" format).
  @MainActor static func saveZip(_ urls: [URL], suggested: String) {
    guard !urls.isEmpty else { return }
    let panel = NSSavePanel()
    panel.nameFieldStringValue = suggested + ".zip"
    panel.allowedContentTypes = [.zip]
    guard panel.runModal() == .OK, let dest = panel.url else { return }
    let staging = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
      .appendingPathComponent(suggested, isDirectory: true)
    try? FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
    var used = Set<String>()
    for u in urls {
      var name = u.lastPathComponent
      var n = 2
      while used.contains(name) { name = "\(u.deletingPathExtension().lastPathComponent) \(n).\(u.pathExtension)"; n += 1 }
      used.insert(name)
      try? FileManager.default.copyItem(at: u, to: staging.appendingPathComponent(name))
    }
    try? FileManager.default.removeItem(at: dest)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
    p.arguments = ["-c", "-k", "--sequesterRsrc", "--keepParent", staging.path, dest.path]
    try? p.run(); p.waitUntilExit()
    NSWorkspace.shared.activateFileViewerSelecting([dest])
  }

  /// "Show in Finder" for a chat's file (owner, 2026-11-16: "show file in folder or save as"): the cached copy lives in
  /// ~/Library/Caches, which is no place to show him, so the file goes to Downloads first (as Telegram and Messages
  /// do) and the Finder shows it there. A file already saved there unchanged is shown again rather than copied twice.
  @MainActor static func showInFinder(_ urls: [URL]) {
    let saved = urls.compactMap { try? saveToDownloads($0) }
    guard !saved.isEmpty else { NSSound.beep(); return }
    NSWorkspace.shared.activateFileViewerSelecting(saved)
  }

  /// [file] copied into [folder] (Downloads by default) under its own name, "name 2.ext" if a different file has it.
  nonisolated static func saveToDownloads(_ file: URL, folder: URL? = nil) throws -> URL {
    let fm = FileManager.default
    let dir = folder ?? fm.urls(for: .downloadsDirectory, in: .userDomainMask)[0]
    try fm.createDirectory(at: dir, withIntermediateDirectories: true)
    let base = file.deletingPathExtension().lastPathComponent, ext = file.pathExtension
    var n = 1
    while true {
      let name = n == 1 ? file.lastPathComponent : (ext.isEmpty ? "\(base) \(n)" : "\(base) \(n).\(ext)")
      let dest = dir.appendingPathComponent(name)
      if !fm.fileExists(atPath: dest.path) { try fm.copyItem(at: file, to: dest); return dest }
      if fm.contentsEqual(atPath: dest.path, andPath: file.path) { return dest }
      n += 1
    }
  }

  /// Asks where to save [file] (one file; several go to a folder the owner picks), then saves a copy there.
  @MainActor static func saveAs(_ urls: [URL]) {
    guard !urls.isEmpty else { return }
    if urls.count == 1, let u = urls.first {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = u.lastPathComponent
      panel.canCreateDirectories = true
      guard panel.runModal() == .OK, let dest = panel.url else { return }
      do {
        if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
        try FileManager.default.copyItem(at: u, to: dest)
      } catch { NSAlert(error: error).runModal() }
    } else {
      let panel = NSOpenPanel()
      panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
      panel.prompt = String(localized: "Save Here")
      panel.message = String(localized: "Choose where to save \(urls.count) files")
      guard panel.runModal() == .OK, let dir = panel.url else { return }
      for u in urls { _ = try? saveToDownloads(u, folder: dir) }
    }
  }

  @MainActor static func share(_ urls: [URL]) {
    guard !urls.isEmpty, let window = NSApp.keyWindow, let view = window.contentView else { return }
    let mouse = window.mouseLocationOutsideOfEventStream
    let p = view.convert(mouse, from: nil)
    NSSharingServicePicker(items: urls).show(relativeTo: NSRect(x: p.x, y: p.y, width: 1, height: 1), of: view, preferredEdge: .minY)
  }
}

/// A file's picture: the image itself, or Quick Look's thumbnail of the document, or its kind's symbol meanwhile.
struct FileThumbnail: View {
  let fileId: String
  let name: String
  let kind: String
  let backend: Backend
  /// The pixel size asked of Quick Look; the view itself fills whatever frame its parent gives it.
  var size: CGSize = CGSize(width: 160, height: 120)
  @State private var image: NSImage?

  var body: some View {
    // The background takes the parent's size; the picture is drawn over it and clipped to it, so an aspect-filled
    // photo can never be wider than its cell.
    Rectangle().fill(Color.primary.opacity(0.05))
      .overlay {
        if let image {
          Image(nsImage: image).resizable().aspectRatio(contentMode: kind == "photo" ? .fill : .fit)
            .padding(kind == "photo" ? 0 : 10)
        } else {
          Image(systemName: FileThumbnail.symbol(kind: kind, name: name)).font(.system(size: 30)).foregroundStyle(Color.accentColor.opacity(0.8))
        }
      }
      .clipped()
      .task(id: fileId) { await load() }
  }

  static func symbol(kind: String, name: String) -> String {
    switch kind {
    case "photo": "photo"
    case "video": "film"
    case "audio", "voice": "waveform"
    case "transcript": "text.quote"
    default: name.lowercased().hasSuffix(".pdf") ? "doc.richtext" : "doc.text"
    }
  }

  private func load() async {
    guard let url = try? await FileCache.shared.url(fileId: fileId, name: name, backend: backend) else { return }
    let scale = NSScreen.main?.backingScaleFactor ?? 2
    let req = QLThumbnailGenerator.Request(fileAt: url, size: size, scale: scale, representationTypes: .thumbnail)
    if let rep = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: req) { image = rep.nsImage }
    else if kind == "photo" { image = NSImage(contentsOf: url) }
  }
}

// feature: files
// feature: files.sort_search
/// Every file in the owner's chats, or one chat's (the inspector): as icons or as a list with columns (Name · Chat ·
/// Size · Date Added · Kind, each header sorts), searched as he types (names and chats at once, the server's search for
/// typos and the files' text a moment later), filtered by kind, chat, date and sender (removable chips), grouped by
/// date when in date order. Quick Look (Space or double-click), Open, Share, Save as Zip, Save As…, Show in Finder and
/// Show in Chat work on the selection in both views.
struct FilesBrowser: View {
  let store: Store
  @Bindable var model: FilesModel
  /// The inspector's narrow version (one chat, no chat names, icons only).
  var compact = false
  @State private var selection: Set<String> = []
  @State private var preview: URL?
  @State private var previewItems: [URL] = []
  @State private var busy = false
  @State private var customRange = false
  @FocusState private var gridFocused: Bool

  init(store: Store, model: FilesModel, compact: Bool = false, selection: Set<String> = []) {
    self.store = store; self.model = model; self.compact = compact
    _selection = State(initialValue: selection)
  }

  private var selected: [FileItem] { model.items.filter { selection.contains($0.id) } }
  private var layout: FilesLayout { compact ? .grid : model.layout }
  private var searching: Bool { !model.query.trimmingCharacters(in: .whitespaces).isEmpty }

  var body: some View {
    VStack(spacing: 0) {
      FilesHeader(model: model, compact: compact, chats: chatsWithFiles, customRange: $customRange)
        .padding(.horizontal, compact ? 12 : 16).padding(.vertical, 10)
      let chips = model.chips { id in store.chat(id)?.displayTitle ?? model.all.first { $0.chatId == id }?.chatTitle }
      if !chips.isEmpty || searching {
        FilesChipsBar(chips: chips, count: model.rows.count, searching: model.searching, compact: compact) { model.remove($0) }
          .padding(.bottom, 8)
      }
      Divider()
      Group {
        switch layout {
        case .grid: grid
        case .list: list
        }
      }
      .overlay {
        if model.rows.isEmpty && !model.loading { empty }
      }
      if !selection.isEmpty {
        Divider()
        HStack(spacing: 10) {
          Text("\(selection.count) selected").foregroundStyle(.secondary).findProbe("files", "selected")
          Spacer()
          if busy { ProgressView().controlSize(.small) }
          Button { Task { await withFiles(selected) { FileActions.share($0) } } } label: { Label("Share", systemImage: "square.and.arrow.up") }
          Button { Task { await withFiles(selected) { FileActions.saveZip($0, suggested: zipName) } } } label: {
            Label("Save as Zip", systemImage: "archivebox")
          }
          .buttonStyle(.glassProminent)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
      }
    }
    .findProbe("files", "browser")
    .quickLookPreview($preview, in: previewItems)
    .task(id: model.scope ?? 0) { await model.reload() }
    // Back online: what was sent meanwhile.
    .onChange(of: store.live) { _, live in if live { Task { await model.reload() } } }
    .task(id: model.query) {
      // Typing: the names here answer at once; the server is asked once he pauses.
      try? await Task.sleep(nanoseconds: 250_000_000)
      guard !Task.isCancelled else { return }
      await model.search()
    }
    .onChange(of: model.rows) { _, rows in
      // What the filters hid is no longer selected (Share and Zip act on what he sees).
      let shown = Set(rows.map(\.id))
      if !selection.isSubset(of: shown) { selection.formIntersection(shown) }
    }
  }

  // MARK: views

  private var grid: some View {
    ScrollView {
      // Tiles hang from the top: one with two lines of matching text under it must not lift its picture above the row's.
      LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 120 : 160, maximum: 220), spacing: 14, alignment: .top)], spacing: 16) {
        ForEach(model.groups) { group in
          Section {
            ForEach(group.rows) { r in
              FileTile(row: r, backend: store.backend, selected: selection.contains(r.id), showChat: !compact && model.chatId == nil)
                .findProbe("tile:\(r.id)", "tile")
                .onTapGesture(count: 2) { primary(r.item) }
                .simultaneousGesture(TapGesture().onEnded { tap(r.item) })
                .contextMenu { menu(for: selection.contains(r.id) ? selected : [r.item]) }
            }
          } header: {
            if !group.title.isEmpty {
              Text(group.title).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
            }
          }
        }
      }
      .padding(16)
    }
    .focusable()
    .focusEffectDisabled()
    .focused($gridFocused)
    .onKeyPress(.space) {
      if let f = selected.first { quickLook(f); return .handled }
      return .ignored
    }
  }

  private var list: some View {
    FilesTable(model: model, selection: $selection,
               primary: { ids in if let f = model.items.first(where: { ids.contains($0.id) }) { primary(f) } },
               menu: { ids in AnyView(menu(for: model.items.filter { ids.contains($0.id) })) })
      .onKeyPress(.space) {
        if let f = selected.first { quickLook(f); return .handled }
        return .ignored
      }
  }

  @ViewBuilder private var empty: some View {
    let narrowed = searching || !model.filters.isEmpty
    if narrowed {
      ContentUnavailableView {
        Label("No files match", systemImage: "magnifyingglass")
      } description: {
        Text(model.error ?? String(localized: "Try another name, or fewer filters."))
      } actions: {
        if !model.filters.isEmpty { Button("Clear Filters") { model.filters = FileFilters() } }
      }
    } else {
      ContentUnavailableView("No files yet", systemImage: "folder",
                             description: Text(model.error ?? String(localized: "Files you and the bot send show up here.")))
    }
  }

  /// The chats that have files, for the Chat filter (A to Z).
  private var chatsWithFiles: [ChatChoice] {
    var seen = Set<Int64>(), out: [ChatChoice] = []
    for f in model.all where f.chatId != 0 && seen.insert(f.chatId).inserted {
      out.append(ChatChoice(id: f.chatId, title: store.chat(f.chatId)?.displayTitle ?? f.chatTitle))
    }
    return out.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
  }

  private var zipName: String {
    if let id = model.chatId, let c = store.chat(id) { return String(localized: "\(c.displayTitle) files") }
    return String(localized: "Suslik files")
  }

  // MARK: actions

  private func tap(_ f: FileItem) {
    gridFocused = true
    let items = model.items
    if NSEvent.modifierFlags.contains(.command) {
      if selection.contains(f.id) { selection.remove(f.id) } else { selection.insert(f.id) }
    } else if NSEvent.modifierFlags.contains(.shift), let anchor = items.firstIndex(where: { selection.contains($0.id) }),
              let i = items.firstIndex(of: f) {
      selection.formUnion(items[min(anchor, i)...max(anchor, i)].map(\.id))
    } else {
      selection = [f.id]
    }
  }

  /// Double-click: a transcript opens its meeting, anything else shows in Quick Look.
  private func primary(_ f: FileItem) {
    if let r = TranscriptFile.recording(f.fileId) { openRecording(r) } else { quickLook(f) }
  }

  private func quickLook(_ f: FileItem) {
    Task {
      let group = selection.count > 1 && selection.contains(f.id) ? selected : [f]
      await withFiles(group) { urls in
        previewItems = urls
        preview = urls[group.firstIndex(of: f) ?? 0]
      }
    }
  }

  /// The menu for [group] (the selection when he right-clicks inside it, else the one file).
  @ViewBuilder private func menu(for group: [FileItem]) -> some View {
    if let f = group.first {
      Button("Quick Look") { quickLook(f) }
      Button("Open") { Task { await withFiles([f]) { NSWorkspace.shared.open($0[0]) } } }
      Button("Show in Finder") { Task { await withFiles(group) { FileActions.showInFinder($0) } } }
      Button(group.count > 1 ? String(localized: "Save \(group.count) Files…") : String(localized: "Save As…")) {
        Task { await withFiles(group) { FileActions.saveAs($0) } }
      }
      Divider()
      Button("Share…") { Task { await withFiles(group) { FileActions.share($0) } } }
      Button(group.count > 1 ? String(localized: "Save \(group.count) Files as Zip…") : String(localized: "Save as Zip…")) {
        Task { await withFiles(group) { FileActions.saveZip($0, suggested: zipName) } }
      }
      if let r = TranscriptFile.recording(f.fileId) {
        Divider()
        Button("Open Recording") { openRecording(r) }
      } else if !compact {
        Divider()
        Button("Show in Chat") { NotificationCenter.default.post(name: .suslikShow, object: "chat:\(f.chatId):\(f.messageId)") }
      }
    }
  }

  private func openRecording(_ id: String) {
    NotificationCenter.default.post(name: .suslikShow, object: "meeting:\(id):transcript")
  }

  private func withFiles(_ files: [FileItem], _ action: @escaping ([URL]) -> Void) async {
    guard !files.isEmpty else { return }
    busy = true; defer { busy = false }
    do { action(try await FileCache.shared.urls(files, backend: store.backend)) }
    catch { NSSound.beep() }
  }
}

/// A chat in the Chat filter.
struct ChatChoice: Identifiable, Hashable {
  let id: Int64
  let title: String
}

/// The bar above the files: the search, then Filter, Sort and the grid/list switch (as in Finder's toolbar, but in the
/// view: toolbar items that come and go with a place churn AppKit's toolbar).
struct FilesHeader: View {
  @Bindable var model: FilesModel
  let compact: Bool
  let chats: [ChatChoice]
  @Binding var customRange: Bool

  var body: some View {
    ViewThatFits(in: .horizontal) {
      HStack(spacing: 8) {
        search.frame(minWidth: 180, maxWidth: 320).findProbe("files", "search")
        Spacer(minLength: 8)
        controls
      }
      VStack(alignment: .leading, spacing: 8) {
        search.findProbe("files", "search")
        HStack(spacing: 8) { controls; Spacer(minLength: 0) }
      }
      // The inspector at its narrowest: the menus as their symbols (their names are in their tooltips).
      VStack(alignment: .leading, spacing: 8) {
        search.findProbe("files", "search")
        HStack(spacing: 8) { controls; Spacer(minLength: 0) }.labelStyle(.iconOnly)
      }
    }
    .popover(isPresented: $customRange, arrowEdge: .bottom) {
      FilesRangePicker(range: model.filters.range) { model.filters.range = $0; customRange = false }
    }
  }

  private var search: some View {
    SearchField(text: $model.query, prompt: compact ? String(localized: "Search files") : String(localized: "Search names, chats and contents"))
  }

  @ViewBuilder private var controls: some View {
    FilesFilterMenu(model: model, compact: compact, chats: chats, customRange: $customRange).findProbe("files", "filter")
    FilesSortMenu(model: model).findProbe("files", "sort")
    if !compact {
      Picker("View", selection: $model.layout) {
        Image(systemName: "square.grid.2x2").help("as Icons").tag(FilesLayout.grid)
        Image(systemName: "list.bullet").help("as List").tag(FilesLayout.list)
      }
      .pickerStyle(.segmented).labelsHidden().fixedSize()
      .help("Show as icons or as a list")
      .findProbe("files", "view")
    }
  }
}

/// Filter ▾: kinds (any of them), chat, when, who sent it. Each choice becomes a chip under the bar.
struct FilesFilterMenu: View {
  @Bindable var model: FilesModel
  let compact: Bool
  let chats: [ChatChoice]
  @Binding var customRange: Bool

  var body: some View {
    Menu {
      Section("Kind") {
        ForEach(FileType.allCases) { t in
          Toggle(isOn: Binding(get: { model.filters.types.contains(t) },
                               set: { on in if on { model.filters.types.insert(t) } else { model.filters.types.remove(t) } })) {
            Label(t.title, systemImage: t.symbol)
          }
        }
      }
      if model.scope == nil, !chats.isEmpty {
        Section("Chat") {
          Menu(model.filters.chatId.flatMap { id in chats.first { $0.id == id }?.title } ?? String(localized: "Any Chat")) {
            Button("Any Chat") { model.filters.chatId = nil }
            Divider()
            ForEach(chats) { c in
              Toggle(c.title, isOn: Binding(get: { model.filters.chatId == c.id }, set: { model.filters.chatId = $0 ? c.id : nil }))
            }
          }
        }
      }
      Section("Date Added") {
        ForEach(FileDateRange.presets, id: \.self) { r in
          Toggle(r.title(), isOn: Binding(get: { model.filters.range == r }, set: { model.filters.range = $0 ? r : nil }))
        }
        Button("Custom Range…") { customRange = true }
      }
      Section("Sent By") {
        ForEach(FileFrom.allCases) { f in
          Toggle(f.title, isOn: Binding(get: { model.filters.from == f }, set: { model.filters.from = $0 ? f : nil }))
        }
      }
      Divider()
      Button("Clear Filters") { model.filters = FileFilters() }.disabled(model.filters.isEmpty)
    } label: {
      Label("Filter", systemImage: model.filters.isEmpty ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
    }
    .fixedSize()
    .help("Show only some kinds, one chat, a period, or who sent them")
  }
}

/// Sort ▾: the column and its direction (Finder's "Sort By").
struct FilesSortMenu: View {
  @Bindable var model: FilesModel

  var body: some View {
    Menu {
      Picker("Sort By", selection: Binding(get: { model.sort.field }, set: { model.sort = FileSort($0) })) {
        ForEach(FileSort.Field.allCases) { Text($0.title).tag($0) }
      }
      .pickerStyle(.inline)
      Picker("Order", selection: $model.sort.ascending) {
        Text(model.sort.orderTitles.descending).tag(false)
        Text(model.sort.orderTitles.ascending).tag(true)
      }
      .pickerStyle(.inline)
    } label: {
      Label(model.sort.field.title, systemImage: "arrow.up.arrow.down")
    }
    .fixedSize()
    .help("Sort files")
  }
}

/// From one day to another (both included).
struct FilesRangePicker: View {
  @State private var from: Date
  @State private var to: Date
  let apply: (FileDateRange) -> Void

  init(range: FileDateRange?, apply: @escaping (FileDateRange) -> Void) {
    self.apply = apply
    if case .custom(let a, let b) = range { _from = State(initialValue: a); _to = State(initialValue: b) }
    else {
      let now = Date()
      _from = State(initialValue: Calendar.current.date(byAdding: .day, value: -30, to: now) ?? now)
      _to = State(initialValue: now)
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Added between").font(.headline)
      Form {
        DatePicker("From", selection: $from, displayedComponents: .date)
        DatePicker("To", selection: $to, in: from..., displayedComponents: .date)
      }
      .formStyle(.columns)
      HStack {
        Spacer()
        Button("Apply") { apply(.custom(from: from, to: to)) }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(16)
    .frame(width: 280)
  }
}

/// The filters as chips (× takes one away) and how many files are shown.
struct FilesChipsBar: View {
  let chips: [FileChip]
  let count: Int
  let searching: Bool
  let compact: Bool
  let remove: (FileChip) -> Void

  var body: some View {
    HStack(spacing: 8) {
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 6) {
          ForEach(chips) { c in RemovableChip(icon: c.symbol, label: c.label, compact: compact) { remove(c) }.findProbe("files", "chip:\(c.id)") }
        }
      }
      if searching { ProgressView().controlSize(.small) }
      Text("\(count) files").font(.callout).foregroundStyle(.secondary).monospacedDigit().lineLimit(1).fixedSize().findProbe("files", "count")
    }
    .padding(.horizontal, compact ? 12 : 16)
  }
}

/// The list view: Finder's columns, each header sorts (again: the other direction); date headers in date order.
struct FilesTable: View {
  @Bindable var model: FilesModel
  @Binding var selection: Set<String>
  let primary: (Set<String>) -> Void
  let menu: (Set<String>) -> AnyView

  var body: some View {
    Group {
      if model.sort.field == .date {
        Table(of: FileRow.self, selection: $selection, sortOrder: sortOrder) { columns } rows: {
          ForEach(model.groups) { g in
            Section(g.title) { ForEach(g.rows) { TableRow($0) } }
          }
        }
      } else {
        Table(of: FileRow.self, selection: $selection, sortOrder: sortOrder) { columns } rows: {
          ForEach(model.rows) { TableRow($0) }
        }
      }
    }
    .contextMenu(forSelectionType: String.self) { ids in menu(ids) } primaryAction: { ids in primary(ids) }
  }

  @TableColumnBuilder<FileRow, KeyPathComparator<FileRow>>
  private var columns: some TableColumnContent<FileRow, KeyPathComparator<FileRow>> {
    TableColumn("Name", value: \FileRow.name) { r in FileNameCell(row: r) }
      .width(min: 140, ideal: 170)
    TableColumn("Chat", value: \FileRow.chat) { r in
      Text(r.item.chatTitle).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail).help(r.item.chatTitle)
    }
    .width(min: 64, ideal: 80)
    TableColumn("Size", value: \FileRow.size) { r in
      Text(r.item.size > 0 ? ByteCountFormatter.string(fromByteCount: r.item.size, countStyle: .file) : "—")
        .foregroundStyle(.secondary).monospacedDigit().lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
    }
    .width(min: 52, ideal: 56, max: 110)
    TableColumn("Date Added", value: \FileRow.date) { r in
      Text(FileDates.long(r.item.date)).foregroundStyle(.secondary).lineLimit(1)
    }
    .width(min: 84, ideal: 100)
    TableColumn("Kind", value: \FileRow.kind) { r in
      Text(r.item.fileType.singular).foregroundStyle(.secondary).lineLimit(1).findProbe("cell:\(r.id)", "kind")
    }
    .width(min: 56, ideal: 64)
  }

  /// The header's sort indicator and clicks, as the model's order: a new column starts in its own direction (newest,
  /// largest, A to Z), the same column again flips.
  private var sortOrder: Binding<[KeyPathComparator<FileRow>]> {
    Binding(get: { [FilesTable.comparator(model.sort)] }, set: { new in
      guard let c = new.first, let field = FilesTable.field(c.keyPath) else { return }
      model.sort = field == model.sort.field ? FileSort(field, ascending: c.order == .forward) : FileSort(field)
    })
  }

  static func comparator(_ s: FileSort) -> KeyPathComparator<FileRow> {
    let o: SortOrder = s.ascending ? .forward : .reverse
    switch s.field {
    case .date: return KeyPathComparator(\FileRow.date, order: o)
    case .name: return KeyPathComparator(\FileRow.name, order: o)
    case .size: return KeyPathComparator(\FileRow.size, order: o)
    case .kind: return KeyPathComparator(\FileRow.kind, order: o)
    case .chat: return KeyPathComparator(\FileRow.chat, order: o)
    }
  }

  static func field(_ k: PartialKeyPath<FileRow>) -> FileSort.Field? {
    let fields: [(PartialKeyPath<FileRow>, FileSort.Field)] = [(\FileRow.date, .date), (\FileRow.name, .name), (\FileRow.size, .size),
                                                                (\FileRow.kind, .kind), (\FileRow.chat, .chat)]
    return fields.first { $0.0 == k }?.1
  }
}

/// The Name column: the file type's Finder icon, the name with what matched in bold, and the matching text under it.
struct FileNameCell: View {
  let row: FileRow

  var body: some View {
    HStack(spacing: 7) {
      Image(nsImage: FileIcons.icon(for: row.item)).resizable().frame(width: 18, height: 18)
      VStack(alignment: .leading, spacing: 1) {
        Text(Highlight.text(row.item.name, row.nameHighlights, base: .primary)).lineLimit(1).truncationMode(.middle)
        if !row.snippet.isEmpty {
          let s = Snippet.around(row.snippet, row.highlights)
          Text(Highlight.text(s.text, s.spans, base: .secondary)).font(.caption).lineLimit(1)
        }
      }
    }
    .opacity(row.item.missing ? 0.45 : 1)
    .help(row.item.missing ? String(localized: "This file is no longer on the server") : row.item.name)
  }
}

/// Finder's icon for a file's type (by its extension: nothing is downloaded for it).
@MainActor enum FileIcons {
  private static var cache: [String: NSImage] = [:]
  static func icon(for f: FileItem) -> NSImage {
    let ext = (f.name as NSString).pathExtension.lowercased()
    let key = ext.isEmpty ? f.mimeType : ext
    if let i = cache[key] { return i }
    let type = (ext.isEmpty ? nil : UTType(filenameExtension: ext)) ?? UTType(mimeType: f.mimeType) ?? .data
    let i = NSWorkspace.shared.icon(for: type)
    cache[key] = i
    return i
  }
}

/// A content match's text, trimmed to start a little before the first match so the match is in view on one line.
enum Snippet {
  static func around(_ text: String, _ spans: [Range<Int>], lead: Int = 24) -> (text: String, spans: [Range<Int>]) {
    guard let first = spans.map(\.lowerBound).min(), first > lead else { return (text, spans) }
    let u = Array(text.utf16)
    var cut = first - lead
    // Start at a word: the next space after the cut, if it is before the match.
    if let space = u[cut..<first].firstIndex(of: 32) { cut = space + 1 }
    // Never inside a surrogate pair.
    if cut < u.count, UTF16.isTrailSurrogate(u[cut]) { cut += 1 }
    let rest = String(decoding: u[cut...], as: UTF16.self)
    return ("…" + rest, spans.map { ($0.lowerBound - cut + 1)..<($0.upperBound - cut + 1) })
  }
}

enum FileDates {
  /// "Today, 14:05", "Yesterday, 09:12", "12 Nov, 18:40", "3 Mar 2025, 18:40" (the list's Date Added column: the
  /// year only when it is not this one, so the column stays narrow).
  static func long(_ t: TimeInterval, now: Date = Date()) -> String {
    guard t > 0 else { return "—" }
    let d = Date(timeIntervalSince1970: t)
    let cal = Calendar.current
    let time = d.formatted(date: .omitted, time: .shortened)
    if cal.isDateInToday(d) { return String(localized: "Today, \(time)") }
    if cal.isDateInYesterday(d) { return String(localized: "Yesterday, \(time)") }
    let day = cal.isDate(d, equalTo: now, toGranularity: .year) ? d.formatted(.dateTime.day().month(.abbreviated))
      : d.formatted(.dateTime.day().month(.abbreviated).year())
    return "\(day), \(time)"
  }
}

/// The system's search field (magnifier, ×, Esc clears), bound to a string.
struct SearchField: NSViewRepresentable {
  @Binding var text: String
  var prompt: String

  func makeNSView(context: Context) -> NSSearchField {
    let f = NSSearchField()
    f.placeholderString = prompt
    f.delegate = context.coordinator
    f.sendsSearchStringImmediately = true
    f.sendsWholeSearchString = false
    f.setContentHuggingPriority(.defaultLow, for: .horizontal)
    return f
  }

  func updateNSView(_ f: NSSearchField, context: Context) {
    if f.stringValue != text { f.stringValue = text }
    if f.placeholderString != prompt { f.placeholderString = prompt }
    context.coordinator.text = $text
  }

  func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

  @MainActor final class Coordinator: NSObject, NSSearchFieldDelegate {
    var text: Binding<String>
    init(text: Binding<String>) { self.text = text }
    func controlTextDidChange(_ n: Notification) {
      guard let f = n.object as? NSSearchField else { return }
      text.wrappedValue = f.stringValue
    }
  }
}

struct FileTile: View {
  let row: FileRow
  let backend: Backend
  let selected: Bool
  let showChat: Bool
  private var file: FileItem { row.item }

  var body: some View {
    // Finder's icon view: a grey plate behind the selected picture, its name in an accent capsule.
    VStack(spacing: 4) {
      FileThumbnail(fileId: file.fileId, name: file.name, kind: file.kind, backend: backend, size: CGSize(width: 220, height: 130))
        .frame(maxWidth: .infinity)
        .frame(height: 118)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
        .padding(5)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(selected ? Color.primary.opacity(0.1) : .clear))
      Text(Highlight.text(file.name, row.nameHighlights, base: selected ? .white : .primary, strong: selected ? .white : .primary)).font(.callout).lineLimit(1).truncationMode(.middle)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(Capsule().fill(selected ? Color.accentColor : .clear))
        .findProbe("tile:\(row.id)", "name")
      if row.snippet.isEmpty {
        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
      } else {
        let s = Snippet.around(row.snippet, row.highlights, lead: 12)
        Text(Highlight.text(s.text, s.spans, base: .secondary)).font(.caption).lineLimit(2).multilineTextAlignment(.center)
      }
    }
    .padding(4)
    .contentShape(Rectangle())
    .opacity(file.missing ? 0.45 : 1)
    .help(file.missing ? String(localized: "This file is no longer on the server") : file.name)
  }

  private var subtitle: String {
    var parts: [String] = []
    if showChat, !file.chatTitle.isEmpty { parts.append(file.chatTitle) }
    parts.append(Dates.short(file.date))
    if file.size > 0 { parts.append(ByteCountFormatter.string(fromByteCount: file.size, countStyle: .file)) }
    return parts.joined(separator: " · ")
  }
}

/// The Files place's middle column: the chats, picked as in a Mail or Finder sidebar; the pick is the Chat filter (the
/// other filters are in the Filter menu above the files).
struct FilesFilterList: View {
  let store: Store
  @Bindable var model: FilesModel

  var body: some View {
    List(selection: Binding<Int64?>(get: { model.chatId ?? 0 }, set: { model.chatId = ($0 ?? 0) == 0 ? nil : $0 })) {
      Label("All Chats", systemImage: "bubble.left.and.bubble.right").tag(Int64(0))
      Section("Chats") {
        ForEach(store.chats) { c in
          Label {
            Text(c.displayTitle).lineLimit(1)
          } icon: {
            AvatarView(avatar: c.avatar, title: c.displayTitle, size: 20)
          }
          .tag(c.id)
        }
      }
    }
    .listStyle(.sidebar)
  }
}

