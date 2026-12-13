import AppKit
import SwiftUI
import SuslikKit

// feature: meetings.export
/// Saving or sharing meetings as Markdown files (owner: "let me mass share transcript+summary files").
/// A small sheet asks what goes in (summary and transcript, summary only, transcript only) and, for several meetings,
/// a file each or all in one; then the details load ("Loading 2 of 5…") and the files go to a Save panel (one file),
/// a folder (several), or the system's share menu. Meetings that cannot be loaded are left out and named.
@MainActor enum MeetingExportUI {
  enum Action: Sendable { case save, share }

  struct Request: Identifiable {
    let id = UUID()
    var ids: [String]
    var action: Action
    /// Share one meeting as text, not as a file: the sheet opens on "Text" and "Summary only". feature: meetings.share_summary
    var text = false
  }

  /// Opens the sheet (RootView presents `Sections.exportRequest`).
  static func save(_ ids: [String], sections: Sections) { ask(ids, .save, sections) }
  static func share(_ ids: [String], sections: Sections) { ask(ids, .share, sections) }
  /// One meeting's summary as text, through the system's share menu (as the iPhone's Share the Summary as Text).
  /// feature: meetings.share_summary
  static func shareSummary(_ id: String, sections: Sections) { sections.exportRequest = Request(ids: [id], action: .share, text: true) }

  private static func ask(_ ids: [String], _ action: Action, _ sections: Sections) {
    guard !ids.isEmpty else { return }
    sections.exportRequest = Request(ids: ids, action: action)
  }

  /// What sharing one meeting as text shares: the same Markdown the iPhone's Share the Summary as Text shares and a file
  /// would hold (MeetingExport.markdown), here with what the sheet says to include. feature: meetings.share_summary
  static func text(_ d: MeetingDetail, content: MeetingExport.Content) -> String { MeetingExport.markdown(d, content: content) }

  /// Writes one file where the owner says (a Save panel named "2026-11-12 Title.md"), or several into a folder side by
  /// side (never over a file already there); the Finder then shows what was saved. `note` names what was left out.
  static func write(_ files: [MeetingExport.File], note: String?) {
    guard !files.isEmpty else { return }
    let fm = FileManager.default
    if files.count == 1, let f = files.first {
      let panel = NSSavePanel()
      panel.nameFieldStringValue = f.name
      panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
      panel.canCreateDirectories = true
      if let note { panel.message = note }
      guard panel.runModal() == .OK, let dest = panel.url else { return }
      do {
        try f.text.write(to: dest, atomically: true, encoding: .utf8)
        NSWorkspace.shared.activateFileViewerSelecting([dest])
      } catch { NSAlert(error: error).runModal() }
      return
    }
    let panel = NSOpenPanel()
    panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.canCreateDirectories = true
    panel.prompt = String(localized: "Save Here")
    panel.message = [String(localized: "Choose where to save \(files.count) files"), note].compactMap { $0 }.joined(separator: "\n")
    guard panel.runModal() == .OK, let dir = panel.url else { return }
    var saved: [URL] = []
    for f in files {
      var dest = dir.appendingPathComponent(f.name)
      var n = 2
      while fm.fileExists(atPath: dest.path) {
        dest = dir.appendingPathComponent((f.name as NSString).deletingPathExtension + " \(n).md"); n += 1
      }
      if (try? f.text.write(to: dest, atomically: true, encoding: .utf8)) != nil { saved.append(dest) }
    }
    if saved.count < files.count { NSSound.beep() }
    if !saved.isEmpty { NSWorkspace.shared.activateFileViewerSelecting(saved) }
  }

  /// The files in a fresh folder under the temporary directory, for the share menu (earlier shares' folders go).
  static func temporary(_ files: [MeetingExport.File]) throws -> [URL] { try MeetingExport.temporary([files])[0] }
}

extension View {
  /// The save / share sheet for meetings, wherever it was asked for (list menu, selection panel, meeting header).
  func meetingExport(_ sections: Sections) -> some View {
    modifier(MeetingExportPresenter(sections: sections))
  }
}

private struct MeetingExportPresenter: ViewModifier {
  @Bindable var sections: Sections
  func body(content: Content) -> some View {
    content.sheet(item: $sections.exportRequest) { r in MeetingExportSheet(sections: sections, request: r) }
  }
}

/// What to put in the files, then Save… or Share…: the same choices as the phone's share sheet.
struct MeetingExportSheet: View {
  let sections: Sections
  let request: MeetingExportUI.Request
  @Environment(\.dismiss) private var dismiss
  @State private var content: MeetingExport.Content = .both
  @State private var layout: MeetingExport.Layout = .perMeeting
  /// One meeting shared as text rather than as a Markdown file. feature: meetings.share_summary
  @State private var asText = false
  /// Loading: how many details are in (nil when not loading).
  @State private var loaded: Int?
  @State private var leftOut: [String] = []
  @State private var anchor = ShareAnchor()
  @State private var picker: SharePickerDelegate?

  /// `loaded` / `leftOut`: drawn mid-way, for the snapshots.
  init(sections: Sections, request: MeetingExportUI.Request, loaded: Int? = nil, leftOut: [String] = []) {
    self.sections = sections; self.request = request
    _loaded = State(initialValue: loaded); _leftOut = State(initialValue: leftOut)
    _asText = State(initialValue: request.text && request.action == .share && request.ids.count == 1)
    _content = State(initialValue: request.text ? .summary : .both)
  }

  private var count: Int { request.ids.count }

  private var title: String {
    switch request.action {
    case .save: count == 1 ? String(localized: "Save Meeting") : String(localized: "Save \(count) Meetings")
    case .share: count == 1 ? String(localized: "Share Meeting") : String(localized: "Share \(count) Meetings")
    }
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 16) {
      Text(title).font(.headline)
      Form {
        Picker("Include:", selection: $content) {
          ForEach(MeetingExport.Content.allCases) { Text(Self.label($0)).tag($0) }
        }
        .pickerStyle(.radioGroup)
        // feature: meetings.share_summary
        if request.action == .share && count == 1 {
          Picker("Share as:", selection: $asText) {
            Text("A Markdown file").tag(false)
            Text("Text").tag(true)
          }
          .pickerStyle(.radioGroup)
        }
        if count > 1 {
          Picker("Files:", selection: $layout) {
            ForEach(MeetingExport.Layout.allCases) { Text(Self.label($0)).tag($0) }
          }
          .pickerStyle(.radioGroup)
        }
      }
      .formStyle(.columns)
      .disabled(loaded != nil)
      if let loaded {
        ProgressView(value: Double(loaded), total: Double(max(count, 1))) {
          Text("Loading \(min(loaded + 1, count)) of \(count)…").font(.callout).foregroundStyle(.secondary)
        }
      }
      if !leftOut.isEmpty {
        Text("Couldn't load, left out: \(leftOut.joined(separator: ", "))")
          .font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
      }
      HStack {
        Spacer()
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
        Button(request.action == .save ? String(localized: "Save…") : String(localized: "Share…")) { Task { await go() } }
          .keyboardShortcut(.defaultAction)
          .disabled(loaded != nil)
          .background(ShareAnchorView(anchor: anchor))
      }
    }
    .padding(20)
    .frame(width: 380)
  }

  static func label(_ c: MeetingExport.Content) -> String { c.title }

  static func label(_ l: MeetingExport.Layout) -> String {
    switch l {
    case .perMeeting: String(localized: "One file per meeting")
    case .oneFile: String(localized: "All in one file")
    }
  }

  private func go() async {
    leftOut = []
    loaded = 0
    var details: [MeetingDetail] = []
    var failed: [String] = []
    for id in request.ids {
      do { details.append(try await sections.detail(id)) }
      catch { failed.append(sections.recording(id)?.displayTitle ?? id) }
      loaded = details.count + failed.count
    }
    loaded = nil
    leftOut = failed
    guard !details.isEmpty else { NSSound.beep(); return }
    let files = MeetingExport.files(details, content: content, layout: layout)
    let note = failed.isEmpty ? nil : String(localized: "Couldn't load, left out: \(failed.joined(separator: ", "))")
    switch request.action {
    case .save:
      MeetingExportUI.write(files, note: note)
      dismiss()
    case .share:
      do {
        // One meeting as text (feature: meetings.share_summary), else its files.
        let items: [Any]
        if asText, details.count == 1 { items = [MeetingExportUI.text(details[0], content: content)] } else { items = try MeetingExportUI.temporary(files) }
        guard let view = anchor.view else { return }
        let p = NSSharingServicePicker(items: items)
        let d = SharePickerDelegate(window: view.window?.sheetParent ?? view.window) { dismiss() }
        picker = d
        p.delegate = d
        p.show(relativeTo: view.bounds, of: view, preferredEdge: .minY)
      } catch { NSAlert(error: error).runModal() }
    }
  }
}

/// The Share… button's view, for the share menu to hang from.
@MainActor final class ShareAnchor { weak var view: NSView? }

private struct ShareAnchorView: NSViewRepresentable {
  let anchor: ShareAnchor
  func makeNSView(context: Context) -> NSView { let v = NSView(); anchor.view = v; return v }
  func updateNSView(_ v: NSView, context: Context) { anchor.view = v }
}

/// Closes the sheet once a service is picked (or the menu is dismissed); a service that shows its own window (Mail,
/// AirDrop) hangs it on the main window, not on the closing sheet.
@MainActor final class SharePickerDelegate: NSObject, @preconcurrency NSSharingServicePickerDelegate, @preconcurrency NSSharingServiceDelegate {
  weak var window: NSWindow?
  let done: @MainActor () -> Void
  init(window: NSWindow?, done: @escaping @MainActor () -> Void) { self.window = window; self.done = done }

  func sharingServicePicker(_ picker: NSSharingServicePicker, delegateFor service: NSSharingService) -> NSSharingServiceDelegate? { self }

  func sharingServicePicker(_ picker: NSSharingServicePicker, didChoose service: NSSharingService?) {
    done()
  }

  func sharingService(_ service: NSSharingService, sourceWindowForShareItems items: [Any], sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
    window
  }
}
