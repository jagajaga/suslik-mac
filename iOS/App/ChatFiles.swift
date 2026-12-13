import QuickLook
import SwiftUI
import UIKit
import SuslikKit
import SuslikUI

// feature: chat.images, chat.files
// iOS only: what a message's files open over the iPhone's chat (the Mac opens them in its own Quick Look panel,
// AttachmentsView): Quick Look with the message's other files beside the one tapped (a picture full size, zoomed and
// moved with two fingers; its share button saves to Photos or Files), the share sheet, or a copy saved in Files. Each
// file is downloaded once (the shared FileCache); the file tapped is found by its own id (the shared QuickLookPick).
struct OpensMessageFiles: ViewModifier {
  let attachments: [Attachment]
  @Environment(\.backend) private var backend
  @State private var preview: URL?
  @State private var items: [URL] = []
  @State private var requests = QuickLookRequests()
  @State private var handed: HandedFile?

  func body(content: Content) -> some View {
    content
      .environment(\.openMessageFile) { a, action in run(a, action) }
      .quickLookPreview($preview, in: items)
      .sheet(item: $handed) { h in
        Group {
          if h.save { SaveToFiles(url: h.url) { handed = nil } } else { ShareSheet(items: [h.url]) }
        }
        .ignoresSafeArea()
      }
      .task { await demo() }
  }

  /// A newer tap wins: an older, slower download that lands after it opens nothing.
  private func run(_ a: Attachment, _ action: MessageFileAction) {
    guard let backend, !a.missing else { return }
    let n = requests.begin()
    Task {
      switch action {
      case .open:
        let picked = await QuickLookPick.load(attachments, clicked: a.fileId, backend: backend)
        guard requests.isLatest(n), let picked else { return }
        items = picked.items
        preview = picked.shown
      case .share, .save:
        guard let u = try? await FileCache.shared.url(for: a, backend: backend), requests.isLatest(n) else { return }
        handed = HandedFile(url: u, save: action == .save)
      }
    }
  }

  /// The captures (demo only): "reply-picture" the trip reply's first picture full size, "reply-file" Chat B's
  /// spreadsheet, each in Quick Look.
  private func demo() async {
    guard let screen = PhoneLaunch.current.screen, backend is DemoBackend else { return }
    var wanted: Attachment?
    if screen == "reply-picture" { wanted = attachments.first(where: \.isImage) }
    if screen == "reply-file" { wanted = attachments.first { !$0.isImage } }
    guard let wanted else { return }
    try? await Task.sleep(for: .milliseconds(1200))
    run(wanted, .open)
  }
}

/// A downloaded file handed to the share sheet or to Save to Files.
struct HandedFile: Identifiable {
  let url: URL
  let save: Bool
  var id: String { (save ? "save:" : "share:") + url.path }
}

// feature: chat.files
// iOS only: one of a message's files in the iPhone's chat (the Mac's are tiles with Quick Look's thumbnail): its kind's
// icon, its name and size; a tap opens it in Quick Look, its menu opens, shares or saves it in Files.
struct ChatFileRow: View {
  let attachment: Attachment
  @Environment(\.openMessageFile) private var openFile

  private var kind: FileType { FileType.of(mime: attachment.mimeType, kind: "", name: attachment.name) }

  private var detail: String {
    attachment.missing ? String(localized: "No longer on the server") : ByteCountFormatter.string(fromByteCount: attachment.size, countStyle: .file)
  }

  var body: some View {
    Button { openFile?(attachment, .open) } label: {
      HStack(spacing: 10) {
        Image(systemName: kind.symbol).font(.body).foregroundStyle(Color.accentColor)
          .frame(width: 34, height: 34)
          .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.accentColor.opacity(0.12)))
        VStack(alignment: .leading, spacing: 1) {
          Text(attachment.name).font(.subheadline).foregroundStyle(.primary).lineLimit(1).truncationMode(.middle)
          Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: 240, alignment: .leading)
      }
      .padding(.leading, 6).padding(.trailing, 12).padding(.vertical, 6)
      .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(uiColor: .secondarySystemBackground)))
      .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }
    .buttonStyle(.plain)
    .disabled(attachment.missing)
    .accessibilityHint("Opens the file")
    .contextMenu {
      if !attachment.missing {
        Button("Open", systemImage: "eye") { openFile?(attachment, .open) }
        Button("Share…", systemImage: "square.and.arrow.up") { openFile?(attachment, .share) }
        Button("Save to Files…", systemImage: "folder") { openFile?(attachment, .save) }
      }
    }
  }
}

// iOS only: the system's Save to Files (UIDocumentPickerViewController exporting a copy) for a message's file; the Mac
// saves with its save panel (FileActions.saveAs).
struct SaveToFiles: UIViewControllerRepresentable {
  let url: URL
  let done: () -> Void

  func makeCoordinator() -> Coordinator { Coordinator(done: done) }

  func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
    let picker = UIDocumentPickerViewController(forExporting: [url], asCopy: true)
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ vc: UIDocumentPickerViewController, context: Context) {}

  final class Coordinator: NSObject, UIDocumentPickerDelegate {
    let done: () -> Void
    init(done: @escaping () -> Void) { self.done = done }
    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) { done() }
    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) { done() }
  }
}
