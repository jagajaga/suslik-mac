import AppKit
import QuickLook
import QuickLookThumbnailing
import SwiftUI
import SuslikKit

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

  /// Downloaded already (no request needed).
  func has(fileId: String, name: String) -> Bool { FileManager.default.fileExists(atPath: path(fileId, name).path) }

  func url(fileId: String, name: String, backend: Backend) async throws -> URL {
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
/// Every file in the owner's chats, or one chat's: a grid with kind filter, name search, Quick Look (Space or
/// double-click), Open, Share, Save as Zip, and "Show in Chat".
struct FilesBrowser: View {
  let store: Store
  @Bindable var model: FilesModel
  /// The inspector's narrow version (one chat, no chat names).
  var compact = false
  @State private var selection: Set<String> = []
  @State private var preview: URL?
  @State private var previewItems: [URL] = []
  @State private var busy = false
  @FocusState private var gridFocused: Bool

  private var selected: [FileItem] { model.items.filter { selection.contains($0.id) } }

  var body: some View {
    VStack(spacing: 0) {
      // As in Photos: the kinds as one segmented control (a menu when it does not fit), then the name search. The
      // search stays in the view: a toolbar field that came and went with the Files place would churn the toolbar.
      ViewThatFits(in: .horizontal) {
        HStack(spacing: 10) {
          Picker("Kind", selection: $model.kind) { ForEach(FileKind.allCases) { Text($0.title).tag($0) } }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
          search.frame(minWidth: 160, maxWidth: 240)
        }
        VStack(spacing: 8) {
          Picker("Kind", selection: $model.kind) { ForEach(FileKind.allCases) { Text($0.title).tag($0) } }
            .pickerStyle(.segmented).labelsHidden().fixedSize()
          search
        }
        VStack(spacing: 8) {
          Picker("Kind", selection: $model.kind) { ForEach(FileKind.allCases) { Text($0.title).tag($0) } }
            .pickerStyle(.menu).fixedSize()
          search
        }
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, compact ? 12 : 16).padding(.vertical, 10)
      Divider()
      ScrollView {
        // Grouped by day, as Photos and Finder's Recents do.
        LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 120 : 160, maximum: 220), spacing: 14)], spacing: 16) {
          ForEach(FileDays.group(model.items), id: \.day) { group in
            Section {
              ForEach(group.files) { f in
                FileTile(file: f, backend: store.backend, selected: selection.contains(f.id), showChat: !compact && model.chatId == nil)
                  .onTapGesture(count: 2) { if let r = TranscriptFile.recording(f.fileId) { openRecording(r) } else { quickLook(f) } }
                  .simultaneousGesture(TapGesture().onEnded { tap(f) })
                  .contextMenu { menu(for: f) }
                  .onAppear { if f.id == model.items.last?.id { Task { await model.loadMore() } } }
              }
            } header: {
              Text(group.title).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 4)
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
      .overlay {
        if model.items.isEmpty && !model.loading {
          ContentUnavailableView(model.query.isEmpty ? "No files yet" : "No files match",
                                 systemImage: model.query.isEmpty ? "folder" : "magnifyingglass",
                                 description: Text(model.error ?? (model.query.isEmpty ? String(localized: "Files you and the bot send show up here.") : String(localized: "Try another name or kind."))))
        }
      }
      if !selection.isEmpty {
        Divider()
        HStack(spacing: 10) {
          Text("\(selection.count) selected").foregroundStyle(.secondary)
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
    .quickLookPreview($preview, in: previewItems)
    .task(id: "\(model.kind.rawValue)|\(model.query)|\(model.chatId ?? 0)") {
      try? await Task.sleep(nanoseconds: 200_000_000)  // typing in the search field: one request, not one per key
      guard !Task.isCancelled else { return }
      selection = []
      await model.reload()
    }
  }

  private var search: some View {
    TextField("Search file names", text: $model.query).textFieldStyle(.roundedBorder)
  }

  private var zipName: String {
    if let id = model.chatId, let c = store.chat(id) { return String(localized: "\(c.displayTitle) files") }
    return String(localized: "Suslik files")
  }

  private func tap(_ f: FileItem) {
    gridFocused = true
    if NSEvent.modifierFlags.contains(.command) {
      if selection.contains(f.id) { selection.remove(f.id) } else { selection.insert(f.id) }
    } else if NSEvent.modifierFlags.contains(.shift), let anchor = model.items.firstIndex(where: { selection.contains($0.id) }),
              let i = model.items.firstIndex(of: f) {
      selection.formUnion(model.items[min(anchor, i)...max(anchor, i)].map(\.id))
    } else {
      selection = [f.id]
    }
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

  @ViewBuilder private func menu(for f: FileItem) -> some View {
    let group = selection.contains(f.id) ? selected : [f]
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

  private func openRecording(_ id: String) {
    NotificationCenter.default.post(name: .suslikShow, object: "meeting:\(id):transcript")
  }

  private func withFiles(_ files: [FileItem], _ action: @escaping ([URL]) -> Void) async {
    busy = true; defer { busy = false }
    do { action(try await FileCache.shared.urls(files, backend: store.backend)) }
    catch { NSSound.beep() }
  }
}

struct FileTile: View {
  let file: FileItem
  let backend: Backend
  let selected: Bool
  let showChat: Bool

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
      Text(file.name).font(.callout).lineLimit(1).truncationMode(.middle)
        .foregroundStyle(selected ? Color.white : Color.primary)
        .padding(.horizontal, 6).padding(.vertical, 1)
        .background(Capsule().fill(selected ? Color.accentColor : .clear))
      Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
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

/// The Files place's middle column: the chats that have files, selected as in a Mail or Finder sidebar (the kinds
/// are the segmented control above the grid).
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

