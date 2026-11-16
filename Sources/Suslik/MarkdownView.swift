import QuickLook
import SwiftUI
import UniformTypeIdentifiers
import SuslikKit

// feature: chat.markdown
/// A bot reply: Markdown blocks (headings, lists, quotes, code with a copy button) with inline styling.
struct MarkdownView: View {
  let text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      ForEach(Array(Markdown.blocks(text).enumerated()), id: \.offset) { _, block in
        switch block {
        case .paragraph(let s):
          SelectableText(text: Markdown.inline(s))
        case .heading(let level, let s):
          SelectableText(text: Markdown.inline(s), font: MarkdownView.heading(level))
            .padding(.top, 4)
        case .bullet(let items):
          VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { _, item in
              SelectableText(text: Markdown.inline(item), marker: "•")
            }
          }
        case .numbered(let start, let items):
          VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(items.enumerated()), id: \.offset) { i, item in
              SelectableText(text: Markdown.inline(item), marker: "\(start + i).")
            }
          }
        case .quote(let s):
          HStack(spacing: 10) {
            Rectangle().fill(Color.accentColor.opacity(0.6)).frame(width: 3)
            SelectableText(text: Markdown.inline(s), color: .secondaryLabelColor)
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
  }

  /// Heading sizes as SwiftUI's .title2 / .title3 / .headline, bold.
  nonisolated static func heading(_ level: Int) -> NSFont {
    let style: NSFont.TextStyle = level == 1 ? .title2 : level == 2 ? .title3 : .headline
    let base = NSFont.preferredFont(forTextStyle: style)
    return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(.bold), size: base.pointSize) ?? base
  }
}

// feature: chat.code
struct CodeBlock: View {
  let language: String
  let code: String
  @State private var copied = false
  @Environment(\.chatTextScale) private var scale

  /// Long enough that wrapping in the chat loses its shape: offered whole in a window of its own.
  private var long: Bool {
    let lines = code.split(separator: "\n", omittingEmptySubsequences: false)
    return lines.count > 30 || lines.contains { $0.count > 72 }
  }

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
          .help("The code as written: no wrapping, scroll sideways")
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

struct AvatarView: View {
  let avatar: Avatar
  let title: String
  let size: CGFloat
  @Environment(\.backend) private var backend
  @State private var picture: NSImage?

  var body: some View {
    ZStack {
      Circle().fill(Color(hex: avatar.color) ?? .gray)
      if let picture {
        Image(nsImage: picture).resizable().aspectRatio(contentMode: .fill).frame(width: size, height: size).clipShape(Circle())
      } else if !avatar.emoji.isEmpty {
        Text(avatar.emoji).font(.system(size: size * 0.5))
      } else {
        Text(initials).font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
      }
    }
    .frame(width: size, height: size)
    // The chat's picture (512×512 on its colour) once downloaded; `version` changes with every new picture.
    .task(id: "\(avatar.fileId ?? "")-\(avatar.version)") {
      guard let id = avatar.fileId, let backend else { picture = nil; return }
      if let u = try? await FileCache.shared.url(fileId: id, name: "avatar-v\(avatar.version)", backend: backend) { picture = NSImage(contentsOf: u) }
    }
  }

  private var initials: String {
    title.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined().uppercased()
  }
}

// feature: chat.files
/// A message's files: pictures as pictures, other files as tiles with Quick Look's thumbnail. Click for Quick Look.
struct AttachmentsView: View {
  let attachments: [Attachment]
  let store: Store
  @State private var preview: URL?
  @State private var items: [URL] = []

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
          Button("Open") { Task { if let u = try? await url(a) { NSWorkspace.shared.open(u) } } }
          Button("Show in Finder") { Task { if let u = try? await url(a) { FileActions.showInFinder([u]) } } }
          Button("Save As…") { Task { if let u = try? await url(a) { FileActions.saveAs([u]) } } }
          Button("Share…") { Task { if let u = try? await url(a) { FileActions.share([u]) } } }
        }
      }
    }
    .quickLookPreview($preview, in: items)
  }

  private func picture(_ a: Attachment) -> some View {
    ChatImage(attachment: a, backend: store.backend).help(a.name)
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
    try await FileCache.shared.url(fileId: a.fileId, name: a.name, backend: store.backend)
  }

  private func open(_ a: Attachment) {
    Task {
      var urls: [URL] = []
      for x in attachments where !x.missing { if let u = try? await url(x) { urls.append(u) } }
      guard let u = try? await url(a) else { NSSound.beep(); return }
      items = urls
      preview = u
    }
  }
}

extension Color {
  init?(hex: String) {
    var s = hex.trimmingCharacters(in: .whitespaces)
    if s.hasPrefix("#") { s.removeFirst() }
    guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
    self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
  }
}

// feature: chat.images
/// A picture in the chat, whole (owner, 2026-11-16: "Images must not be cut in the chat"): the image file itself at
/// its own proportions, scaled to fit, never cropped and never a blurry thumbnail. Its shape is known once it is
/// loaded (bot files often come without a size); until then a placeholder of the size given, or 4:3.
struct ChatImage: View {
  let attachment: Attachment
  let backend: Backend
  /// The widest a picture is drawn, and the tallest (a very tall one is scaled down whole, not cut).
  static let maxWidth: CGFloat = 560
  static let maxHeight: CGFloat = 640
  @State private var image: NSImage?
  @State private var failed = false
  /// Not downloaded by itself (Settings ▸ Storage ▸ Download files automatically): waits for a click.
  @State private var held = false

  private var aspect: CGFloat {
    if let s = image?.size, s.width > 0, s.height > 0 { return s.width / s.height }
    if attachment.width > 0, attachment.height > 0 { return CGFloat(attachment.width) / CGFloat(attachment.height) }
    return 4 / 3
  }

  /// The drawn size: no wider than the picture itself or the limits, the height following its proportions.
  private var size: CGSize {
    var w = ChatImage.maxWidth
    if let s = image?.size, s.width > 0 { w = min(w, s.width) }
    var h = w / aspect
    if h > ChatImage.maxHeight { h = ChatImage.maxHeight; w = h * aspect }
    return CGSize(width: w, height: h)
  }

  var body: some View {
    let s = size
    Group {
      if let image {
        Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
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
    .frame(maxWidth: s.width)
    .aspectRatio(aspect, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    .task(id: attachment.fileId) { await load() }
  }

  private func load(force: Bool = false) async {
    guard image == nil else { return }
    if !force, !FileCache.shared.has(fileId: attachment.fileId, name: attachment.name), !Prefs.shared.autoDownload.allows(size: attachment.size) {
      held = true
      return
    }
    guard let url = try? await FileCache.shared.url(fileId: attachment.fileId, name: attachment.name, backend: backend),
          let img = NSImage(contentsOf: url) else { failed = true; return }
    // The point size of the picture at the screen's scale (a 2x screenshot draws at half its pixel width, as in Preview).
    if let rep = img.representations.first, rep.pixelsWide > 0, rep.pixelsHigh > 0 {
      let scale = NSScreen.main?.backingScaleFactor ?? 2
      img.size = CGSize(width: CGFloat(rep.pixelsWide) / scale, height: CGFloat(rep.pixelsHigh) / scale)
    }
    image = img
  }
}
