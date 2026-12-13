import SwiftUI
import UIKit
import UniformTypeIdentifiers
import SuslikKit
import SuslikUI

// The iPhone message box's draft kept and shared, and its own Paste taking pictures and files (ChatScreen wires them).

// feature: chat.drafts, chats.sync.drafts
// iOS only: the iPhone composer's draft as he types (the Mac's ChatView does the same inline around its AppKit-hosted
// composer): every change kept for the chat and sent to his other devices after the typing pause (Store.draftEdited),
// at once when the box loses the keyboard; another device's draft into the box while he is not typing here; the
// message a kept draft replies to shown once it is loaded.
struct ComposerDraftSync: ViewModifier {
  let store: Store
  let chatId: Int64
  /// What the box holds now (words, mentions, files, reply).
  let draft: ChatDraft
  /// Whether the box has the keyboard.
  let focused: Bool
  /// Another device's draft was taken for this chat: into the box.
  let arrived: () -> Void
  /// More messages loaded: the reply a kept draft points at may be among them.
  let loaded: () -> Void

  func body(content: Content) -> some View {
    content
      .onChange(of: draft) { _, d in store.drafts.set(d, for: chatId) }
      .onChange(of: store.draftArrivals[chatId]) { _, _ in arrived() }
      .onChange(of: focused) { _, on in store.composerFocused(chatId, on) }
      .onChange(of: store.messages[chatId]?.count) { _, _ in loaded() }
  }

  /// A kept draft's files that are still on this iPhone (a copy the system cleared is left out).
  static func kept(_ files: [URL]?) -> [URL] {
    (files ?? []).filter { FileManager.default.fileExists(atPath: $0.path) }
  }
}

// feature: chat.paste
// iOS only: Paste in the message box's own menu (long press, or ⌘V on a keyboard) takes a picture or a file copied in
// another app into the composer, as the Mac's composer does with ⌘V (Paste.swift). SwiftUI's text field pastes only
// text, so the text view under it is given UIKit's paste configuration and paste delegate when it gets the keyboard.
struct ComposerPasting: ViewModifier {
  /// Whether the message box has the keyboard (only its pastes are taken).
  let active: Bool
  /// The pasted pictures and files, to copy into the composer.
  let take: @MainActor ([NSItemProvider]) -> Void
  @State private var paste = ComposerPaste()

  func body(content: Content) -> some View {
    content
      .onChange(of: active, initial: true) { _, on in paste.active = on }
      .onReceive(NotificationCenter.default.publisher(for: UITextView.textDidBeginEditingNotification)) { n in
        guard let view = n.object as? UITextView else { return }
        paste.take = take
        // The box's focus follows the text view's keyboard a moment later: only the message box's view is changed.
        Task { @MainActor in
          try? await Task.sleep(for: .milliseconds(100))
          paste.attach(to: view)
        }
      }
  }
}

/// The message box's paste delegate: a picture or a file pasted goes to the composer; words paste as words.
@MainActor final class ComposerPaste: NSObject, @preconcurrency UITextPasteDelegate {
  var active = false
  var take: (@MainActor ([NSItemProvider]) -> Void)?
  /// The delegate the text view had (SwiftUI's, if any): everything that is not a picture or a file still goes to it.
  private weak var previous: (any UITextPasteDelegate)?

  /// Pictures and files the box accepts besides text.
  static let fileTypes: [String] = ([.image, .png, .jpeg, .heic, .tiff, .gif, .pdf, .fileURL, .movie, .audio] as [UTType]).map(\.identifier)

  /// Whether a pasted item with these types is a file or a picture to attach (a copied file always is; anything that
  /// also carries words pastes as words, as on the Mac).
  static func attaches(_ types: [String]) -> Bool {
    let list = types.compactMap { UTType($0) }
    if list.contains(where: { $0.conforms(to: .fileURL) }) { return true }
    if list.contains(where: { $0.conforms(to: .plainText) }) { return false }
    return list.contains { $0.conforms(to: .image) || $0.conforms(to: .pdf) || $0.conforms(to: .audiovisualContent) }
  }

  func attach(to view: UITextView) {
    guard active, view.pasteDelegate !== self else { return }
    previous = view.pasteDelegate
    let config = (view.pasteConfiguration?.copy() as? UIPasteConfiguration)
      ?? UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.text.identifier, UTType.plainText.identifier, UTType.url.identifier])
    config.addAcceptableTypeIdentifiers(Self.fileTypes)
    view.pasteConfiguration = config
    view.pasteDelegate = self
  }

  func textPasteConfigurationSupporting(_ textPasteConfigurationSupporting: any UITextPasteConfigurationSupporting,
                                        transform item: any UITextPasteItem) {
    let provider = item.itemProvider
    if active, let take, Self.attaches(provider.registeredTypeIdentifiers) {
      item.setNoResult()
      take([provider])
      return
    }
    if previous?.textPasteConfigurationSupporting?(textPasteConfigurationSupporting, transform: item) == nil { item.setDefaultResult() }
  }
}

// feature: chat.text_size
/// The captures' chat text size: "chat-text-size" shows a chat three steps bigger (nothing he chose is changed).
enum ChatTextSizeCapture {
  @MainActor static var fixed: Double? { PhoneLaunch.current.screen == "chat-text-size" ? 1.35 : nil }
}
