import AppKit
import SuslikKit

// feature: meetings.export
/// Saving meeting summaries as Markdown files: one asks where (a Save panel named "2026-11-12 Title.md"), several ask
/// for a folder and are written there side by side; the Finder then shows what was saved.
@MainActor enum MeetingExportUI {
  static func save(_ ids: [String], sections: Sections, transcript: Bool = false) async {
    guard !ids.isEmpty else { return }
    var details: [MeetingDetail] = []
    for id in ids { if let d = try? await sections.detail(id) { details.append(d) } }
    guard !details.isEmpty else { NSSound.beep(); return }
    let fm = FileManager.default
    if details.count == 1, let d = details.first {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = MeetingExport.fileName(d)
      panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
      panel.canCreateDirectories = true
      guard panel.runModal() == .OK, let dest = panel.url else { return }
      do {
        try MeetingExport.markdown(d, transcript: transcript).write(to: dest, atomically: true, encoding: .utf8)
        NSWorkspace.shared.activateFileViewerSelecting([dest])
      } catch { NSAlert(error: error).runModal() }
      return
    }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
    panel.prompt = String(localized: "Save Here")
    panel.message = String(localized: "Choose where to save \(details.count) meeting summaries")
    guard panel.runModal() == .OK, let dir = panel.url else { return }
    var saved: [URL] = []
    for d in details {
      let name = MeetingExport.fileName(d)
      var dest = dir.appendingPathComponent(name)
      var n = 2
      while fm.fileExists(atPath: dest.path) {
        dest = dir.appendingPathComponent((name as NSString).deletingPathExtension + " \(n).md"); n += 1
      }
      if (try? MeetingExport.markdown(d, transcript: transcript).write(to: dest, atomically: true, encoding: .utf8)) != nil { saved.append(dest) }
    }
    if saved.count < details.count { NSSound.beep() }
    if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
  }
}
