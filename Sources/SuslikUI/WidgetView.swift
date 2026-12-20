#if os(macOS)
import AppKit
#else
import UIKit
#endif
import SwiftUI
import WebKit
import SuslikKit

// feature: chat.widgets
/// A bot mini-app under its reply (Android ui/widgets): the bot's HTML in a sandboxed web view with no network (a
/// content blocker refuses every address but the page's own, and the page is served with WidgetPolicy's CSP), the theme's
/// colours, suslik.save/load kept per widget on this device, and suslik.send, which asks the owner before anything goes.
/// The same on the Mac (the expand button opens a window) and the iPhone (a full-screen sheet).
public struct WidgetBlock: View {
  let info: WidgetInfo
  let chatId: Int64
  let store: Store
  /// Shows the widget large (a window on the Mac, a sheet on the iPhone); nil hides the button.
  var expand: (() -> Void)?
  @State private var html: String?
  @State private var failed: String?
  @State private var height: CGFloat

  public init(info: WidgetInfo, chatId: Int64, store: Store, expand: (() -> Void)? = nil) {
    self.info = info; self.chatId = chatId; self.store = store; self.expand = expand
    _height = State(initialValue: CGFloat(info.inlineHeight))
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
        Text(info.title).font(.callout.weight(.semibold)).lineLimit(1)
        Spacer()
        if let expand {
          Button(action: expand) {
            Image(systemName: "arrow.up.left.and.arrow.down.right")
          }
          .buttonStyle(.borderless)
          .help("Open in a Window")
          .accessibilityLabel("Open Large")
          .disabled(html == nil)
        }
      }
      .padding(.horizontal, 12).padding(.vertical, 7)
      Divider()
      Group {
        if let html {
          WidgetWebView(info: info, chatId: chatId, store: store, html: html) { h in
            // The page's own height, within what the bot asked for (or the default) and the gateway's limits.
            height = min(CGFloat(info.height ?? 600), max(120, h))
          }
        } else if let failed {
          VStack(spacing: 6) {
            Image(systemName: "exclamationmark.triangle").font(.title2).foregroundStyle(.secondary)
            Text(failed).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Try Again") { self.failed = nil; Task { await load() } }.controlSize(.small)
          }
          .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
          ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
      }
      .frame(height: height)
      if let media = info.media { MediaGallery(items: media.items).padding(10) }
    }
    .frame(maxWidth: 560)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color.primary.opacity(0.035)))
    .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
    .task(id: info.id) { await load() }
  }

  private func load() async {
    guard html == nil else { return }
    do { html = try await WidgetDocuments.shared.html(chatId: chatId, widgetId: info.id, backend: store.backend) }
    catch { failed = String(localized: "The widget did not load: \(PlainReason.of(error))") }
  }
}

/// Widget documents fetched this session (a widget scrolled away and back does not fetch again).
@MainActor
public final class WidgetDocuments {
  public static let shared = WidgetDocuments()
  private var cache: [String: String] = [:]
  /// What widgets saved, on this device (the demo keeps nothing).
  let state: WidgetState

  private init() {
    state = WidgetState(url: AppRun.demo ? nil
      : AppIdentity.current.supportDirectory.appendingPathComponent("widgets.json"))
  }

  public func html(chatId: Int64, widgetId: String, backend: Backend) async throws -> String {
    if let h = cache[widgetId] { return h }
    let h = try await backend.widgetDocument(chatId: chatId, widgetId: widgetId)
    cache[widgetId] = h
    return h
  }
}

/// The widget large: in a window of its own on the Mac, a full-screen sheet on the iPhone.
public struct WidgetFullView: View {
  let info: WidgetInfo
  let chatId: Int64
  let store: Store
  @State private var html: String?

  public init(info: WidgetInfo, chatId: Int64, store: Store) { self.info = info; self.chatId = chatId; self.store = store }

  public var body: some View {
    VStack(spacing: 0) {
      if let media = info.media { MediaGallery(items: media.items).padding(10) }
      if let html { WidgetWebView(info: info, chatId: chatId, store: store, html: html) { _ in } }
      else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
    .frame(minWidth: 360, minHeight: 240)
    .task { html = try? await WidgetDocuments.shared.html(chatId: chatId, widgetId: info.id, backend: store.backend) }
  }
}

/// The web view itself (WKWebView on both; AppKit's or UIKit's host for it).
@MainActor
struct WidgetWebView {
  let info: WidgetInfo
  let chatId: Int64
  let store: Store
  let html: String
  let onHeight: (CGFloat) -> Void
  @Environment(\.colorScheme) private var scheme

  func makeCoordinator() -> WidgetBridge { WidgetBridge(info: info, chatId: chatId, store: store) }

  func make(_ c: WidgetBridge) -> WKWebView {
    c.onHeight = onHeight
    let cfg = WKWebViewConfiguration()
    cfg.websiteDataStore = .nonPersistent()
    cfg.setURLSchemeHandler(c, forURLScheme: WidgetPolicy.scheme)
    cfg.userContentController.add(c, name: "suslik")
    cfg.userContentController.addUserScript(WKUserScript(source: WidgetPolicy.guardScript, injectionTime: .atDocumentStart, forMainFrameOnly: false))
    cfg.preferences.javaScriptCanOpenWindowsAutomatically = false
    cfg.preferences.isElementFullscreenEnabled = false
    cfg.defaultWebpagePreferences.allowsContentJavaScript = true
    cfg.mediaTypesRequiringUserActionForPlayback = .all
    #if os(iOS)
    cfg.allowsInlineMediaPlayback = true
    cfg.dataDetectorTypes = []
    #endif
    let web = WKWebView(frame: .zero, configuration: cfg)
    web.navigationDelegate = c
    web.uiDelegate = c
    #if os(macOS)
    web.setValue(false, forKey: "drawsBackground")
    web.allowsMagnification = false
    #else
    web.isOpaque = false
    web.backgroundColor = .clear
    web.scrollView.backgroundColor = .clear
    web.allowsLinkPreview = false
    #endif
    web.allowsBackForwardNavigationGestures = false
    c.web = web
    let dark = scheme == .dark
    c.page = WidgetPolicy.compose(html, themeCSS: WidgetPolicy.themeCSS(dark: dark, accent: Platform.accentHex),
                                  dark: dark, saved: WidgetDocuments.shared.state.values(info.id))
    // Nothing but the page's own address loads: the blocker first, then the page.
    WidgetBridge.rules { list in
      if let list { cfg.userContentController.add(list) } else { c.page = nil }
      if c.page != nil { web.load(URLRequest(url: WidgetPolicy.documentURL(info.id))) }
    }
    return web
  }

  static func dismantle(_ web: WKWebView) {
    web.configuration.userContentController.removeScriptMessageHandler(forName: "suslik")
    web.stopLoading()
  }
}

#if os(macOS)
extension WidgetWebView: NSViewRepresentable {
  func makeNSView(context: Context) -> WKWebView { make(context.coordinator) }
  func updateNSView(_ web: WKWebView, context: Context) { context.coordinator.onHeight = onHeight }
  static func dismantleNSView(_ web: WKWebView, coordinator: WidgetBridge) { dismantle(web) }
}
#else
extension WidgetWebView: UIViewRepresentable {
  func makeUIView(context: Context) -> WKWebView { make(context.coordinator) }
  func updateUIView(_ web: WKWebView, context: Context) { context.coordinator.onHeight = onHeight }
  static func dismantleUIView(_ web: WKWebView, coordinator: WidgetBridge) { dismantle(web) }
}
#endif

@MainActor
final class WidgetBridge: NSObject, WKURLSchemeHandler, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
  let info: WidgetInfo
  let chatId: Int64
  let store: Store
  var page: String?
  weak var web: WKWebView?
  var onHeight: (CGFloat) -> Void = { _ in }
  private var asking = false

  init(info: WidgetInfo, chatId: Int64, store: Store) { self.info = info; self.chatId = chatId; self.store = store }

  private static var compiled: WKContentRuleList?

  /// Block every load, then allow the widget scheme (WebKit's content blocker, compiled once).
  static func rules(_ done: @escaping @MainActor (WKContentRuleList?) -> Void) {
    if let compiled { done(compiled); return }
    let json = """
      [{"trigger":{"url-filter":".*"},"action":{"type":"block"}},
       {"trigger":{"url-filter":"^\(WidgetPolicy.scheme):"},"action":{"type":"ignore-previous-rules"}}]
      """
    WKContentRuleListStore.default().compileContentRuleList(forIdentifier: "suslik-widget-v1", encodedContentRuleList: json) { list, _ in
      MainActor.assumeIsolated {
        compiled = list
        done(list)
      }
    }
  }

  // MARK: the page, served from the widget scheme with the sandbox headers

  func webView(_ webView: WKWebView, start task: any WKURLSchemeTask) {
    guard let url = task.request.url, url == WidgetPolicy.documentURL(info.id), let page else {
      task.didFailWithError(URLError(.resourceUnavailable)); return
    }
    let headers = ["Content-Type": "text/html; charset=utf-8", "Content-Security-Policy": WidgetPolicy.csp,
                   "Permissions-Policy": WidgetPolicy.permissions, "Cache-Control": "no-store", "X-Content-Type-Options": "nosniff"]
    let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers)!
    task.didReceive(resp)
    task.didReceive(Data(page.utf8))
    task.didFinish()
  }

  func webView(_ webView: WKWebView, stop task: any WKURLSchemeTask) {}

  // MARK: suslik.save / suslik.send / the page's height

  func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
    // Only the widget's own page (not a frame that slipped through) talks to the app.
    guard message.frameInfo.isMainFrame, message.frameInfo.request.url.map({ $0.host == WidgetPolicy.documentURL(info.id).host }) ?? false,
          let body = message.body as? [String: Any], let op = body["op"] as? String else { return }
    switch op {
    case "save":
      guard let key = body["key"] as? String, key.count <= 200 else { return }
      WidgetDocuments.shared.state.save(info.id, key: key, value: body["value"] as? String)
    case "height":
      if let h = (body["value"] as? NSNumber)?.doubleValue, h.isFinite { onHeight(CGFloat(h)) }
    case "send":
      if let t = body["text"] as? String, let text = WidgetPolicy.sendText(t) { askToSend(text) }
    default: break
    }
  }

  /// suslik.send is never silent: Send, Edit Before Sending (into the composer) or Cancel. One question at a time.
  private func askToSend(_ text: String) {
    guard !asking else { return }
    asking = true
    Task {
      let r = await ask(String(localized: "Send this to the chat?"),
                        String(localized: "“\(info.title)” wants to send this as your message:\n\n\(text)"),
                        [String(localized: "Send"), String(localized: "Edit Before Sending")], sheet: true)
      asking = false
      switch r {
      case 0: await send(text)
      case 1: NotificationCenter.default.post(name: .suslikDraft, object: ComposerDraft(chatId: chatId, text: text))
      default: break
      }
    }
  }

  private func send(_ text: String) async {
    do {
      let m = try await store.backend.sendWidgetResult(chatId: chatId, widgetId: info.id, text: text, clientId: "wr-" + UUID().uuidString)
      store.apply(.message(m))
    } catch {
      _ = await ask(String(localized: "Not sent"), PlainReason.of(error), [], sheet: false)
    }
  }

  /// A question with [buttons] and Cancel (OK alone when there are none): the index of the button picked, nil for
  /// Cancel. The Mac's alert (a sheet on the widget's window when [sheet]); the iPhone's over the screen it is on.
  private func ask(_ title: String, _ message: String, _ buttons: [String], sheet: Bool) async -> Int? {
    #if os(macOS)
    let a = NSAlert()
    a.messageText = title
    a.informativeText = message
    for b in buttons { a.addButton(withTitle: b) }
    a.addButton(withTitle: buttons.isEmpty ? String(localized: "OK") : String(localized: "Cancel"))
    let r: NSApplication.ModalResponse
    if sheet, let w = web?.window {
      r = await withCheckedContinuation { done in a.beginSheetModal(for: w) { done.resume(returning: $0) } }
    } else {
      r = a.runModal()
    }
    let i = r.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
    return i >= 0 && i < buttons.count ? i : nil
    #else
    guard var top = web?.window?.rootViewController else { return nil }
    while let shown = top.presentedViewController { top = shown }
    let host = top
    return await withCheckedContinuation { done in
      let a = UIAlertController(title: title, message: message, preferredStyle: .alert)
      for (i, b) in buttons.enumerated() { a.addAction(UIAlertAction(title: b, style: .default) { _ in done.resume(returning: i) }) }
      a.addAction(UIAlertAction(title: buttons.isEmpty ? String(localized: "OK") : String(localized: "Cancel"), style: .cancel) { _ in
        done.resume(returning: nil)
      })
      host.present(a, animated: true)
    }
    #endif
  }

  // MARK: navigation: the page stays; a link the owner clicks opens in the browser once he says so

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    let main = action.targetFrame?.isMainFrame ?? true
    switch WidgetPolicy.navigation(action.request.url, widgetId: info.id, mainFrame: main, userClicked: action.navigationType == .linkActivated) {
    case .stay: return .allow
    case .deny: return .cancel
    case .askToOpen(let url):
      if await ask(String(localized: "Open \(url.host ?? String(localized: "this link")) in your browser?"), url.absoluteString,
                   [String(localized: "Open")], sheet: false) == 0 {
        Platform.open(url)
      }
      return .cancel
    }
  }

  /// window.open and target=_blank: never a new web view.
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
               windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
    _ = await ask(info.title, String(message.prefix(500)), [], sheet: false)
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
    await ask(info.title, String(message.prefix(500)), [String(localized: "OK")], sheet: false) == 0
  }

  /// Camera, microphone: never.
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
               type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}

/// Text for a chat's composer from elsewhere ("Edit Before Sending" of a widget's result).
public struct ComposerDraft {
  public let chatId: Int64
  public let text: String

  public init(chatId: Int64, text: String) { self.chatId = chatId; self.text = text }
}

extension Notification.Name {
  /// A ComposerDraft: the chat's composer takes the text.
  public static let suslikDraft = Notification.Name("suslik.draft")
}
