import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import SuslikKit
import SuslikUI

// feature: chat.markdown
/// A bot reply: Markdown blocks (headings, lists, quotes, code with a copy button) with inline styling.
struct MarkdownView: View {
  let text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, block in
        switch block {
        case .paragraph(let s):
          SelectableText(text: Markdown.inline(s), sources: true)
        case .heading(let level, let s):
          SelectableText(text: Markdown.inline(s), font: MarkdownView.heading(level))
            .padding(.top, MarkdownHeading.above(level) - 10)
        case .drawing(let d):
          DrawingBlock(source: d)
        case .bullet(let items):
          VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
              SelectableText(text: Markdown.inline(item), marker: "•", sources: true)
            }
          }
        case .numbered(let start, let items):
          VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
              SelectableText(text: Markdown.inline(item), marker: "\(start + i).", sources: true)
            }
          }
        case .quote(let s):
          HStack(spacing: 10) {
            Rectangle().fill(Color.accentColor.opacity(0.6)).frame(width: 3)
            SelectableText(text: Markdown.inline(s), color: .secondaryLabelColor, sources: true)
          }
        case .code(let lang, let code):
          CodeBlock(language: lang, code: code)
        case .table(let t):
          MarkdownTableView(table: t)
        case .rule:
          Divider()
        }
      }
    }
    .font(.body)
    .environment(\.openViewer) { if case .drawing(let d) = $0 { DrawingWindow.open(d) } }
  }

  /// A heading's font: three sizes over the body text's (MarkdownHeading), bold.
  nonisolated static func heading(_ level: Int) -> NSFont {
    .systemFont(ofSize: (NSFont.preferredFont(forTextStyle: .body).pointSize * MarkdownHeading.size(level)).rounded(), weight: .bold)
  }
}

// feature: chat.code
struct CodeBlock: View {
  let language: String
  let code: String
  @State private var copied = false
  @Environment(\.chatTextScale) private var scale

  /// Long enough that wrapping in the chat loses its shape: offered whole in a window of its own.
  private var long: Bool { CodeBlockInfo.isLong(code) }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 12) {
        Text(language.isEmpty ? "code" : language).font(.caption).foregroundStyle(.secondary)
        Spacer()
        if long {
          Button { CodeWindow.open(language: language, code: code) } label: {
            Label("Open in Window", systemImage: "macwindow")
          }
          .buttonStyle(.borderless).font(.caption)
          .help("The code exactly as it is: no wrapping, scroll sideways")
        }
        Button {
          Pasteboard.copy(code)
          copied = true
          Task { try? await Task.sleep(nanoseconds: 1_500_000_000); copied = false }
        } label: {
          Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
        }
        .buttonStyle(.borderless).font(.caption)
      }
      .labelStyle(.titleAndIcon)
      .padding(.horizontal, 12).padding(.vertical, 6)
      // Long lines wrap: nothing runs off the edge unseen (a chat is read, not edited); Open in Window keeps them whole.
      Text(code).font(.system(size: NSFont.preferredFont(forTextStyle: .callout).pointSize * scale, design: .monospaced)).textSelection(.enabled)
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 12).padding(.bottom, 10)
    }
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.06)))
    .contextMenu {
      Button("Copy Code") { Pasteboard.copy(code) }
      Button("Open in Window") { CodeWindow.open(language: language, code: code) }
    }
  }
}

// feature: chat.files
/// A message's files: pictures as pictures, other files as tiles with Quick Look's thumbnail. Click for Quick Look.
struct AttachmentsView: View {
  let attachments: [Attachment]
  let store: Store
  @State private var preview: URL?
  @State private var items: [URL] = []
  @State private var requests = QuickLookRequests()

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      ForEach(attachments) { a in
        Button { open(a) } label: {
          if a.isImage && !a.missing { picture(a) } else { tile(a) }
        }
        .buttonStyle(.plain)
        .disabled(a.missing)
        .contextMenu {
          Button("Quick Look") { open(a) }
          Button("Open") { Task { if let u = try? await url(a) { Platform.open(u) } } }
          Button("Show in Finder") { Task { if let u = try? await url(a) { FileActions.showInFinder([u]) } } }
          Button("Save As…") { Task { if let u = try? await url(a) { FileActions.saveAs([u]) } } }
          Button("Share…") { Task { if let u = try? await url(a) { FileActions.share([u]) } } }
        }
      }
    }
    .quickLookPreview($preview, in: items)
  }

  private func picture(_ a: Attachment) -> some View {
    ChatImage(attachment: a, backend: store.backend, sentFrom: store.sentFrom).help(a.name)
  }

  private func tile(_ a: Attachment) -> some View {
    HStack(spacing: 10) {
      // The Finder's icon for the file's type: a page thumbnail at this size is a blank white square.
      Image(nsImage: NSWorkspace.shared.icon(for: UTType(mimeType: a.mimeType) ?? UTType(filenameExtension: (a.name as NSString).pathExtension) ?? .data))
        .resizable().frame(width: 36, height: 36)
      VStack(alignment: .leading, spacing: 1) {
        Text(a.name).lineLimit(1).truncationMode(.middle)
        Text(a.missing ? String(localized: "No longer on the server") : ByteCountFormatter.string(fromByteCount: a.size, countStyle: .file))
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 6)
    .frame(maxWidth: 320, alignment: .leading)
    .glassEffect(.regular, in: .rect(cornerRadius: 12))
    .opacity(a.missing ? 0.5 : 1)
  }

  private func url(_ a: Attachment) async throws -> URL {
    try await FileCache.shared.url(for: a, backend: store.backend)
  }

  /// Quick Look on [a], the message's other files beside it: each downloaded once, and a newer click wins (QuickLookPick).
  private func open(_ a: Attachment) {
    let n = requests.begin()
    Task {
      let picked = await QuickLookPick.load(attachments, clicked: a.fileId, backend: store.backend)
      guard requests.isLatest(n) else { return }
      guard let picked else { NSSound.beep(); return }
      items = picked.items
      preview = picked.shown
    }
  }
}

// feature: chat.attach
/// His message's pictures and files inside its one bubble (MessageBubble): the pictures as thumbnails on top (one at
/// its own shape, more as a grid), the files as rows on the bubble's colour, at the sizes MessageBubble fixes. The
/// bubble itself is the list's (MessageRowView's), drawn behind this part and the text under it. Click for Quick Look.
struct BubbleMediaView: View {
  let message: Message
  let store: Store
  @State private var preview: URL?
  @State private var items: [URL] = []
  @State private var requests = QuickLookRequests()

  var body: some View {
    let pictures = MessageBubble.pictures(message)
    let files = MessageBubble.files(message)
    let cells = MessageBubble.cells(pictures, width: MessageBubble.innerWidth)
    VStack(alignment: .leading, spacing: MessageBubble.gap) {
      if !pictures.isEmpty {
        ZStack(alignment: .topLeading) {
          ForEach(Array(pictures.enumerated()), id: \.element.fileId) { i, a in
            Button { open(a) } label: {
              ChatImage(attachment: a, backend: store.backend, sentFrom: store.sentFrom, cell: cells[i].size)
            }
            .buttonStyle(.plain)
            .help(a.name)
            .offset(x: cells[i].minX, y: cells[i].minY)
            .contextMenu { menu(a) }
          }
        }
        .frame(width: MessageBubble.innerWidth, height: MessageBubble.picturesHeight(pictures, width: MessageBubble.innerWidth), alignment: .topLeading)
      }
      ForEach(files) { a in
        Button { open(a) } label: { row(a) }
          .buttonStyle(.plain)
          .disabled(a.missing)
          .contextMenu { menu(a) }
      }
    }
    .padding([.top, .horizontal], MessageBubble.inset)
    .frame(width: MessageBubble.width, height: MessageBubble.mediaHeight(message), alignment: .top)
    .quickLookPreview($preview, in: items)
  }

  /// A file in the bubble: its type's icon, its name and size, white on the bubble's colour.
  private func row(_ a: Attachment) -> some View {
    HStack(spacing: 10) {
      Image(nsImage: NSWorkspace.shared.icon(for: UTType(mimeType: a.mimeType) ?? UTType(filenameExtension: (a.name as NSString).pathExtension) ?? .data))
        .resizable().frame(width: 34, height: 34)
      VStack(alignment: .leading, spacing: 1) {
        Text(a.name).lineLimit(1).truncationMode(.middle).foregroundStyle(.white)
        Text(a.missing ? String(localized: "No longer on the server") : ByteCountFormatter.string(fromByteCount: a.size, countStyle: .file))
          .font(.caption).foregroundStyle(.white.opacity(0.8))
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, 8)
    .frame(width: MessageBubble.innerWidth, height: MessageBubble.fileRow, alignment: .leading)
    .background(RoundedRectangle(cornerRadius: MessageBubble.innerRadius, style: .continuous).fill(.white.opacity(0.16)))
    .contentShape(Rectangle())
    .opacity(a.missing ? 0.6 : 1)
  }

  @ViewBuilder private func menu(_ a: Attachment) -> some View {
    Button("Quick Look") { open(a) }
    Button("Open") { Task { if let u = try? await url(a) { Platform.open(u) } } }
    Button("Show in Finder") { Task { if let u = try? await url(a) { FileActions.showInFinder([u]) } } }
    Button("Save As…") { Task { if let u = try? await url(a) { FileActions.saveAs([u]) } } }
    Button("Share…") { Task { if let u = try? await url(a) { FileActions.share([u]) } } }
  }

  private func url(_ a: Attachment) async throws -> URL {
    try await FileCache.shared.url(for: a, backend: store.backend)
  }

  /// Quick Look on [a], the message's other files beside it (QuickLookPick).
  private func open(_ a: Attachment) {
    let n = requests.begin()
    Task {
      let picked = await QuickLookPick.load(message.attachments, clicked: a.fileId, backend: store.backend)
      guard requests.isLatest(n) else { return }
      guard let picked else { NSSound.beep(); return }
      items = picked.items
      preview = picked.shown
    }
  }
}

// feature: chat.images
/// A picture in the chat, whole (owner: "Images must not be cut in the chat"): the image file itself at
/// its own proportions, scaled to fit, never cropped and never a blurry thumbnail. Its shape is known from its pixel size
/// (the attachment's, or the file's once read); until it is decoded, a placeholder of that shape, or 4:3.
/// One he is sending is drawn from the file on this Mac (PictureSource.local), and once sent from that same file until
/// the server's copy is ready: the same picture at the same size throughout, no grey box, no jump.
struct ChatImage: View {
  let attachment: Attachment
  let backend: Backend
  let source: PictureSource
  @State private var image: NSImage?
  /// [image] is what [source] itself shows (not this Mac's file standing in for the server's copy still loading).
  @State private var own = false
  @State private var failed = false
  /// Not downloaded by itself (Settings ▸ Storage ▸ Download files automatically): waits for a click.
  @State private var held = false

  /// A thumbnail filling this box (his message's one bubble, MessageBubble), cropped to it; nil: the whole picture.
  let cell: CGSize?

  /// [sentFrom]: files this Mac sent, server id → path (Store.sentFrom).
  init(attachment: Attachment, backend: Backend, sentFrom: [String: String] = [:], cell: CGSize? = nil) {
    self.attachment = attachment
    self.backend = backend
    self.cell = cell
    let source = PictureSource.of(attachment, sentFrom: sentFrom)
    self.source = source
    // Decoded already (the waiting bubble's picture when its sent copy replaces it): drawn in the very first frame.
    let cached = ChatPictures.cached(source)
    _image = State(initialValue: cached.image)
    _own = State(initialValue: cached.own)
    // His waiting picture, drawn from the cache: kept past it for the sent row that replaces this one.
    if case .local = source, let img = cached.image { ChatPictures.keepOwn(source, img) }
  }

  /// The picture's own point size (its pixels at the screen's scale), if known yet.
  private var natural: CGSize? {
    if let s = image?.size, s.width > 0, s.height > 0 { return s }
    guard attachment.width > 0, attachment.height > 0 else { return nil }
    return CGSize(width: CGFloat(attachment.width) / ChatPictures.scale, height: CGFloat(attachment.height) / ChatPictures.scale)
  }

  var body: some View {
    if let cell {
      picture(fill: true)
        .frame(width: cell.width, height: cell.height)
        .clipShape(RoundedRectangle(cornerRadius: MessageBubble.innerRadius, style: .continuous))
        .contentShape(Rectangle())
        .task(id: attachment.fileId) { await load() }
    } else {
      whole
    }
  }

  private var whole: some View {
    let s = ChatPictures.drawnSize(natural: natural)
    return picture(fill: false)
    // Its shape first, then no larger than drawn: the placeholder (a flexible rectangle) is exactly the picture's box. The
    // other way round it took the column's width for its height (a 310×640 screenshot waited in a 310×1280 box).
    .aspectRatio(s.width / s.height, contentMode: .fit)
    .frame(maxWidth: s.width, maxHeight: s.height)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    .task(id: attachment.fileId) { await load() }
  }

  @ViewBuilder private func picture(fill: Bool) -> some View {
    Group {
      if let image {
        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: fill ? .fill : .fit)
      } else {
        Rectangle().fill(Color.primary.opacity(0.06))
          .overlay {
            if held {
              Button { held = false; Task { await load(force: true) } } label: {
                Label(attachment.size > 0 ? ByteCountFormatter.string(fromByteCount: attachment.size, countStyle: .file) : String(localized: "Download"),
                      systemImage: "arrow.down.circle")
              }
              .buttonStyle(.bordered)
            } else if failed { Image(systemName: "photo").font(.title).foregroundStyle(.secondary) } else { ProgressView().controlSize(.small) }
          }
      }
    }
  }

  private func load(force: Bool = false) async {
    guard !own else { return }
    switch source {
    case .local(let path):
      guard let img = await ChatPictures.load(URL(fileURLWithPath: path), key: .local(path: path)) else { failed = true; return }
      ChatPictures.keepOwn(source, img)
      image = img; own = true
    case .server(let fileId, let sentFrom):
      // His own picture, just sent: drawn from this Mac at once, then from the server's copy (the same pixels).
      if image == nil, let sentFrom, let img = await ChatPictures.load(URL(fileURLWithPath: sentFrom), key: .local(path: sentFrom)) { image = img }
      if !force, !FileCache.shared.has(fileId: fileId, name: attachment.name), !Prefs.shared.autoDownload.allows(size: attachment.size) {
        held = image == nil
        return
      }
      guard let url = try? await FileCache.shared.url(fileId: fileId, name: attachment.name, backend: backend),
            let img = await ChatPictures.load(url, key: source) else { failed = image == nil; return }
      if sentFrom != nil { ChatPictures.keepOwn(source, img) }
      image = img; own = true
    }
  }
}

/// Chat pictures decoded at the size they are drawn: ImageIO's thumbnail of the file, never the whole original (a
/// 1440×2971 screenshot is 17 MB decoded; drawn at 310×640 pt on a 2x screen it needs 620×1280 px, 3 MB). Kept in
/// memory by where they come from, so a row made again (scrolled back, the sent copy replacing the waiting one) draws its
/// picture in its first frame.
enum ChatPictures {
  /// The widest a picture is drawn, and the tallest (a very tall one is scaled down whole, not cut).
  static let maxWidth: CGFloat = 560
  static let maxHeight: CGFloat = 640

  /// The screen's scale: a picture's point size is its pixels at it (a 2x screenshot draws at half its pixel width,
  /// as in Preview).
  @MainActor static var scale: CGFloat { NSScreen.main?.backingScaleFactor ?? 2 }

  /// The size a picture of [natural] points is drawn at: no wider than itself or [maxWidth], no taller than [maxHeight],
  /// its proportions kept. Unknown: 4:3 at [maxWidth].
  static func drawnSize(natural: CGSize?) -> CGSize {
    guard let n = natural, n.width > 0, n.height > 0 else { return CGSize(width: maxWidth, height: maxWidth * 3 / 4) }
    let aspect = n.width / n.height
    var w = min(maxWidth, n.width)
    var h = w / aspect
    if h > maxHeight { h = maxHeight; w = h * aspect }
    return CGSize(width: w, height: h)
  }

  /// A decoded picture: the thumbnail and the original's pixel size (as shown: EXIF-turned).
  struct Decoded: @unchecked Sendable {
    let image: CGImage
    let pixels: CGSize
  }

  /// [url]'s picture decoded no larger than it is drawn at [scale]; nil when it is not a picture. Any thread.
  static func decode(_ url: URL, scale: CGFloat) -> Decoded? {
    guard let src = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
          let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any] else { return nil }
    var w = (p[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue ?? 0
    var h = (p[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue ?? 0
    // EXIF orientations 5-8 are turned a quarter (as FileMeta.of): the thumbnail comes turned, so its size too.
    if ((p[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1) >= 5 { swap(&w, &h) }
    guard w > 0, h > 0 else { return nil }
    let drawn = drawnSize(natural: CGSize(width: w / scale, height: h / scale))
    let longest = Int(ceil(max(drawn.width, drawn.height) * scale))
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true,
      kCGImageSourceThumbnailMaxPixelSize: longest,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(src, 0, options as CFDictionary) else { return nil }
    return Decoded(image: image, pixels: CGSize(width: w, height: h))
  }

  /// The picture to draw: the thumbnail at the original's point size, so the layout follows the original.
  static func image(_ d: Decoded, scale: CGFloat) -> NSImage {
    NSImage(cgImage: d.image, size: CGSize(width: d.pixels.width / scale, height: d.pixels.height / scale))
  }

  @MainActor private static let memory: NSCache<NSString, NSImage> = {
    let c = NSCache<NSString, NSImage>()
    c.totalCostLimit = 96 << 20
    return c
  }()

  private static func key(_ source: PictureSource) -> NSString {
    switch source {
    case .local(let path): "local:" + path as NSString
    case .server(let fileId, _): "file:" + fileId as NSString
    }
  }

  /// Drops every picture the cache holds, as it may do itself at any time (memory pressure, other pictures crowding it);
  /// with [own], his recent ones too (as a long session would push them out). Tests.
  @MainActor static func evict(own alsoOwn: Bool = false) {
    memory.removeAllObjects()
    if alsoOwn { own = [] }
  }

  /// His own pictures of the last few sends: the waiting bubble's (this Mac's file) and, once sent, the server's copy,
  /// held past the cache. The cache may drop any picture at any time, and the sent row that replaces a waiting one reads
  /// its first frame from here: on a busy CI Mac (memory pressure beside a 12 GB VM) the waiting picture was dropped
  /// before Send and the sent row's first frame was the grey box (theSentPictureNeverBlinks). The newest `ownLimit`.
  @MainActor private static var own: [(key: NSString, image: NSImage)] = []
  static let ownLimit = 8

  /// [source]'s picture is one of his own just sent or waiting to be: held among the newest `ownLimit`.
  @MainActor static func keepOwn(_ source: PictureSource, _ image: NSImage) {
    let k = key(source)
    own.removeAll { $0.key == k }
    own.append((k, image))
    if own.count > ownLimit { own.removeFirst(own.count - ownLimit) }
  }

  /// The composers' pictures, by chat, held until they leave the composer (sent or taken out). The cache may drop any
  /// picture at any time (memory pressure, other pictures crowding it), and these are decoded once: one dropped before
  /// Send was missing from the bubble's first frame (aComposerPictureIsInTheBubblesFirstFrame on a busy CI Mac).
  @MainActor private static var held: [Int64: [NSString: NSImage]] = [:]
  /// The pictures each chat's composer has now, decoded or not yet.
  @MainActor private static var wanted: [Int64: Set<NSString>] = [:]

  @MainActor private static func kept(_ k: NSString) -> NSImage? {
    memory.object(forKey: k) ?? held.values.lazy.compactMap { $0[k] }.first ?? own.last { $0.key == k }?.image
  }

  /// What is decoded already for [source]: its own picture, or else (a sent one) this Mac's file it was sent from.
  @MainActor static func cached(_ source: PictureSource) -> (image: NSImage?, own: Bool) {
    if let img = kept(key(source)) { return (img, true) }
    if case .server(_, let sentFrom?) = source, let img = kept(key(.local(path: sentFrom))) { return (img, false) }
    return (nil, false)
  }

  /// [chat]'s composer holds [files] now: their pictures decoded, ready for the waiting bubble, and held until they are
  /// no longer in it.
  @MainActor static func prepare(_ files: [URL], chat: Int64) {
    let pictures = files.filter { Mime.of($0).hasPrefix("image/") }
    let keys = Set(pictures.map { key(.local(path: $0.path)) })
    wanted[chat] = keys.isEmpty ? nil : keys
    held[chat] = held[chat]?.filter { keys.contains($0.key) }
    if held[chat]?.isEmpty == true { held[chat] = nil }
    for f in pictures {
      let k = key(.local(path: f.path))
      if let img = kept(k) { held[chat, default: [:]][k] = img; continue }
      Task {
        guard let img = await load(f, key: .local(path: f.path)), wanted[chat]?.contains(k) == true else { return }
        held[chat, default: [:]][k] = img
      }
    }
  }

  /// [url]'s picture for [key], decoded off the main thread at the size it is drawn, then kept.
  @MainActor static func load(_ url: URL, key source: PictureSource) async -> NSImage? {
    if let img = kept(key(source)) { return img }
    let scale = scale
    guard let d = await Task.detached(priority: .userInitiated, operation: { decode(url, scale: scale) }).value else { return nil }
    let img = image(d, scale: scale)
    memory.setObject(img, forKey: key(source), cost: d.image.bytesPerRow * d.image.height)
    return img
  }
}
