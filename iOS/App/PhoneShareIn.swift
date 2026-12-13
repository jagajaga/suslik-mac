import Foundation
import SuslikKit

// feature: share_in
/// Files another app opened in Suslik (its share sheet's "Open in Suslik" / "Copy to Suslik", which Info.plist's
/// document types ask for): a new chat with the files in its composer and a text file's words in its message field,
/// unsent, so he adds his words and sends (Android's New chat row in its share picker; the Mac's Dock and Open With).
/// Text alone shared from another app (no file) needs a share extension, an App ID and profile of its own: not here.
@MainActor
enum PhoneShareIn {
  /// The new chat's id; nil when none could be made (no connection: the store says why).
  static func open(_ urls: [URL], in store: Store) async -> Int64? {
    // A file reached where it is (not copied in by the system) is read only while allowed.
    let scoped = urls.filter { $0.startAccessingSecurityScopedResource() }
    defer { for u in scoped { u.stopAccessingSecurityScopedResource() } }
    let (files, text) = ShareIn.split(urls)
    guard let chat = await store.shareIntoNewChat(files: files, text: text) else { return nil }
    // The words as the chat's draft too: the composer takes them as it opens (ChatScreen.opened).
    if !text.isEmpty { store.drafts.set(ChatDraft(text: text), for: chat.id) }
    // The system's copies (Documents/Inbox) are not needed once the composer has its own.
    let kept = Set((store.incoming[chat.id]?.files ?? []).map(\.standardizedFileURL))
    for u in urls where isInbox(u) && !kept.contains(u.standardizedFileURL) { try? FileManager.default.removeItem(at: u) }
    return chat.id
  }

  /// Whether [url] is a copy the system put in the app's Documents/Inbox for it (a document another app opened in it).
  nonisolated static func isInbox(_ url: URL) -> Bool { url.standardizedFileURL.path.contains("/Documents/Inbox/") }

  // MARK: the captures

  /// The captures' `-screen share-in` (demo only): a CSV and a text note "copied to Suslik" from another app.
  static func demoFiles() -> [URL] {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("share-in-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let csv = dir.appendingPathComponent("Supplier calls.csv")
    let note = dir.appendingPathComponent("Note.txt")
    try? Data("Supplier,Called,Answer\nNorthwind,Monday,Waiting for prices\nContoso,Tuesday,Sent the order\n".utf8).write(to: csv)
    try? Data("Which supplier should we call again this week?".utf8).write(to: note)
    return [csv, note]
  }
}
