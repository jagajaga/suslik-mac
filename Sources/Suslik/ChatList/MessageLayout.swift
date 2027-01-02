import AppKit
import SuslikKit
import SuslikUI

/// What a message's text is drawn from: two equal specs give the same document.
struct TextSpec: Hashable, Sendable {
  let text: String
  let date: TimeInterval
  let fromBot: Bool
  /// The owner's @-mentions: drawn as tokens that open what they name.
  let mentions: [Mention]
  /// The bot's pictures (drawn inside its document); the owner's go as tiles.
  let images: [Attachment]
  /// Those of them already loaded (sorted file ids): a picture arriving changes the document.
  let loaded: [String]
  let scale: CGFloat
  /// Still being written: its last line, and a drawing at its end, may be half of one.
  let partial: Bool

  init(message m: Message, scale: CGFloat, loaded: Set<String>) {
    text = m.text; date = m.date; fromBot = m.fromBot; self.scale = scale
    mentions = m.fromBot ? [] : MentionText.valid(m.mentions, in: m.text)
    images = m.fromBot ? m.attachments.filter { $0.isImage && !$0.missing } : []
    partial = m.fromBot && m.streaming
    self.loaded = images.map(\.fileId).filter { loaded.contains($0) }.sorted()
  }

  /// Nothing to draw: no text, no pictures.
  var isEmpty: Bool { text.isEmpty && images.isEmpty }
}

/// A message's text laid out at one width, made off the main thread (Telegram's model: the list asks for the height of
/// a row and gets it from here, without laying out on the main thread). The row's text view adopts these TextKit
/// objects as they are: nothing is laid out again when a row scrolls into view.
final class TextLayout: @unchecked Sendable {
  let spec: TextSpec
  /// The width it was asked to fit (the message's column; for the owner's bubble, the widest the text may be).
  let width: CGFloat
  let storage: NSTextStorage
  let layoutManager: NSLayoutManager
  let container: NSTextContainer
  /// The text view's size: as wide as the container (for a bubble, as wide as its longest line), as tall as the text.
  let size: CGSize

  private init(spec: TextSpec, width: CGFloat, storage: NSTextStorage, layoutManager: NSLayoutManager, container: NSTextContainer, size: CGSize) {
    self.spec = spec; self.width = width; self.storage = storage; self.layoutManager = layoutManager; self.container = container; self.size = size
  }

  /// A container's height for "as tall as the text": NSTextView's own (an infinite one makes TextKit skip the
  /// padding and background of code blocks and table cells: NSTextBlock geometry needs a finite height).
  nonisolated static let unbounded: CGFloat = 10_000_000

  /// The same text laid out the same way in a text system of its own (a second text view showing this message: a
  /// container can be drawn by one text view only).
  func copy() -> TextLayout {
    let storage = NSTextStorage(attributedString: self.storage)
    let layoutManager = MentionLayoutManager()
    let container = NSTextContainer(size: self.container.size)
    container.lineFragmentPadding = self.container.lineFragmentPadding
    container.widthTracksTextView = self.container.widthTracksTextView
    layoutManager.addTextContainer(container)
    storage.addLayoutManager(layoutManager)
    layoutManager.ensureLayout(for: container)
    return TextLayout(spec: spec, width: width, storage: storage, layoutManager: layoutManager, container: container, size: size)
  }

  func fits(_ spec: TextSpec, width: CGFloat) -> Bool { self.spec == spec && abs(self.width - width) < 0.5 }

  /// The document of [spec] laid out at [width]; [images]: the loaded pictures. Any thread (one layout, one thread).
  nonisolated static func make(_ spec: TextSpec, width: CGFloat, images: [String: NSImage]) -> TextLayout {
    let document = TextLayout.document(spec, width: width, images: images)
    let storage = NSTextStorage(attributedString: document)
    let layoutManager = MentionLayoutManager()
    let container = NSTextContainer(size: NSSize(width: max(1, width), height: TextLayout.unbounded))
    container.lineFragmentPadding = 0
    container.widthTracksTextView = true
    layoutManager.addTextContainer(container)
    storage.addLayoutManager(layoutManager)
    layoutManager.ensureLayout(for: container)
    var used = layoutManager.usedRect(for: container).size
    if !spec.fromBot {
      // A short message is a short bubble: the container as wide as its longest line (the same lines, laid out again).
      let fitted = min(width, ceil(used.width) + 1)
      if fitted < width - 0.5 {
        container.size = NSSize(width: fitted, height: TextLayout.unbounded)
        layoutManager.ensureLayout(for: container)
        used = layoutManager.usedRect(for: container).size
      }
      return TextLayout(spec: spec, width: width, storage: storage, layoutManager: layoutManager, container: container,
                        size: CGSize(width: container.size.width, height: ceil(used.height)))
    }
    return TextLayout(spec: spec, width: width, storage: storage, layoutManager: layoutManager, container: container,
                      size: CGSize(width: width, height: ceil(used.height)))
  }

  /// The attributed text: the bot's whole Markdown document (MessageDocument), the owner's inline Markdown in white.
  nonisolated static func document(_ spec: TextSpec, width: CGFloat, images: [String: NSImage]) -> NSAttributedString {
    if spec.fromBot {
      var loaded: [String: NSImage] = [:]
      for id in spec.loaded { loaded[id] = images[id] }
      // feature: chat.skill_notices
      return MessageDocument.build(text: SkillNotice.linkify(spec.text, dateSec: spec.date), images: spec.images, loaded: loaded,
                                   color: .labelColor, width: width, scale: spec.scale, partial: spec.partial)
    }
    let base = MessageDocument.body
    let font = spec.scale == 1 ? base : NSFont(descriptor: base.fontDescriptor, size: base.pointSize * spec.scale) ?? base
    let out = NSMutableAttributedString(attributedString: SelectableText.attributed(Markdown.inline(MentionText.markdown(spec.text, mentions: spec.mentions)), font: font, color: .white))
    MentionLook.styleBubble(out, message: spec.text, mentions: spec.mentions, font: font)
    return out
  }

  /// Several layouts at once, spread over the cores (a chat opening, an earlier page, a new text size).
  nonisolated static func make(_ jobs: [(TextSpec, CGFloat)], images: [String: NSImage]) -> [TextLayout] {
    let out = UnsafeMutableBufferPointer<TextLayout?>.allocate(capacity: jobs.count)
    out.initialize(repeating: nil)
    defer { out.deallocate() }
    let slots = Unchecked(out)
    DispatchQueue.concurrentPerform(iterations: jobs.count) { i in
      slots.value[i] = TextLayout.make(jobs[i].0, width: jobs[i].1, images: images)
    }
    return out.map { $0! }
  }
}

/// The pictures of bot messages, loaded once for every chat (a picture is drawn inside its message's document).
@MainActor
final class ChatImages {
  static let shared = ChatImages()
  private(set) var images: [String: NSImage] = [:]
  private var loading: Set<String> = []
  /// A picture arrived: the messages showing it are laid out again.
  static let loadedNotification = Notification.Name("suslikChatImageLoaded")

  var loadedIds: Set<String> { Set(images.keys) }

  func load(_ attachments: [Attachment], backend: Backend) {
    for a in attachments where images[a.fileId] == nil && !loading.contains(a.fileId) {
      loading.insert(a.fileId)
      Task {
        defer { loading.remove(a.fileId) }
        guard let url = try? await FileCache.shared.url(fileId: a.fileId, name: a.name, backend: backend), let img = NSImage(contentsOf: url) else { return }
        if let rep = img.representations.first, rep.pixelsWide > 0 {
          let scale = NSScreen.main?.backingScaleFactor ?? 2
          img.size = CGSize(width: CGFloat(rep.pixelsWide) / scale, height: CGFloat(rep.pixelsHigh) / scale)
        }
        put(img, for: a.fileId)
      }
    }
  }

  /// [image] is the picture [fileId] shows from now on: the messages showing it are laid out again.
  func put(_ image: NSImage, for fileId: String) {
    images[fileId] = image
    NotificationCenter.default.post(name: ChatImages.loadedNotification, object: fileId)
  }
}
