import AppKit
import SwiftUI
import WebKit
import SuslikKit
import SuslikUI

// feature: chat.widgets
/// A bot mini-app under its reply (Android ui/widgets): the bot's HTML in a sandboxed web view with no network (a
/// content blocker refuses every address but the page's own, and the page is served with WidgetPolicy's CSP), the theme's
/// colours, suslik.save/load kept per widget on this Mac, and suslik.send, which asks the owner before anything goes.
struct WidgetBlock: View {
  let info: WidgetInfo
  let chatId: Int64
  let store: Store
  @State private var html: String?
  @State private var failed: String?
  @State private var height: CGFloat

  init(info: WidgetInfo, chatId: Int64, store: Store) {
    self.info = info; self.chatId = chatId; self.store = store
    _height = State(initialValue: CGFloat(info.inlineHeight))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      HStack(spacing: 8) {
        Image(systemName: "puzzlepiece.extension").foregroundStyle(.secondary)
        Text(info.title).font(.callout.weight(.semibold)).lineLimit(1)
        Spacer()
        Button { WidgetWindow.open(info: info, chatId: chatId, store: store) } label: {
          Image(systemName: "arrow.up.left.and.arrow.down.right")
        }
        .buttonStyle(.borderless)
        .help("Open in a Window")
        .disabled(html == nil)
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
    catch { failed = "The widget did not load: " + ((error as? GatewayError)?.message ?? error.localizedDescription) }
  }
}

/// Widget documents fetched this session (a widget scrolled away and back does not fetch again).
@MainActor
final class WidgetDocuments {
  static let shared = WidgetDocuments()
  private var cache: [String: String] = [:]
  /// What widgets saved, on this Mac.
  let state = WidgetState(url: LaunchOptions.current.demo ? nil
    : FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Suslik/widgets.json"))

  func html(chatId: Int64, widgetId: String, backend: Backend) async throws -> String {
    if let h = cache[widgetId] { return h }
    let h = try await backend.widgetDocument(chatId: chatId, widgetId: widgetId)
    cache[widgetId] = h
    return h
  }
}

/// The widget, large, in a window of its own.
enum WidgetWindow {
  @MainActor static func open(info: WidgetInfo, chatId: Int64, store: Store) {
    AuxWindow.show(title: info.title, subtitle: store.chat(chatId)?.displayTitle ?? "", size: CGSize(width: 720, height: 600)) {
      WidgetFullView(info: info, chatId: chatId, store: store)
    }
  }
}

private struct WidgetFullView: View {
  let info: WidgetInfo
  let chatId: Int64
  let store: Store
  @State private var html: String?

  var body: some View {
    Group {
      if let html { WidgetWebView(info: info, chatId: chatId, store: store, html: html) { _ in } }
      else { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
    .frame(minWidth: 360, minHeight: 240)
    .task { html = try? await WidgetDocuments.shared.html(chatId: chatId, widgetId: info.id, backend: store.backend) }
  }
}

struct WidgetWebView: NSViewRepresentable {
  let info: WidgetInfo
  let chatId: Int64
  let store: Store
  let html: String
  let onHeight: (CGFloat) -> Void
  @Environment(\.colorScheme) private var scheme

  func makeCoordinator() -> WidgetBridge { WidgetBridge(info: info, chatId: chatId, store: store) }

  func makeNSView(context: Context) -> WKWebView {
    let c = context.coordinator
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
    let web = WKWebView(frame: .zero, configuration: cfg)
    web.navigationDelegate = c
    web.uiDelegate = c
    web.setValue(false, forKey: "drawsBackground")
    web.allowsMagnification = false
    web.allowsBackForwardNavigationGestures = false
    c.web = web
    let dark = scheme == .dark
    c.page = WidgetPolicy.compose(html, themeCSS: WidgetPolicy.themeCSS(dark: dark, accent: NSColor.controlAccentColor.hexString),
                                  dark: dark, saved: WidgetDocuments.shared.state.values(info.id))
    // Nothing but the page's own address loads: the blocker first, then the page.
    WidgetBridge.rules { list in
      if let list { cfg.userContentController.add(list) } else { c.page = nil }
      if c.page != nil { web.load(URLRequest(url: WidgetPolicy.documentURL(info.id))) }
    }
    return web
  }

  func updateNSView(_ web: WKWebView, context: Context) { context.coordinator.onHeight = onHeight }

  static func dismantleNSView(_ web: WKWebView, coordinator: WidgetBridge) {
    web.configuration.userContentController.removeScriptMessageHandler(forName: "suslik")
    web.stopLoading()
  }
}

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
    let a = NSAlert()
    a.messageText = "Send this to the chat?"
    a.informativeText = "“\(info.title)” wants to send this as your message:\n\n\(text)"
    a.addButton(withTitle: "Send")
    a.addButton(withTitle: "Edit Before Sending")
    a.addButton(withTitle: "Cancel")
    let done: (NSApplication.ModalResponse) -> Void = { [self] r in
      asking = false
      switch r {
      case .alertFirstButtonReturn: Task { await send(text) }
      case .alertSecondButtonReturn: NotificationCenter.default.post(name: .suslikDraft, object: ComposerDraft(chatId: chatId, text: text))
      default: break
      }
    }
    if let w = web?.window { a.beginSheetModal(for: w, completionHandler: done) } else { done(a.runModal()) }
  }

  private func send(_ text: String) async {
    do {
      let m = try await store.backend.sendWidgetResult(chatId: chatId, widgetId: info.id, text: text, clientId: "wr-" + UUID().uuidString)
      store.apply(.message(m))
    } catch {
      let a = NSAlert()
      a.messageText = "Not sent"
      a.informativeText = (error as? GatewayError)?.message ?? error.localizedDescription
      a.runModal()
    }
  }

  // MARK: navigation: the page stays; a link the owner clicks opens in the browser once he says so

  func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
    let main = action.targetFrame?.isMainFrame ?? true
    switch WidgetPolicy.navigation(action.request.url, widgetId: info.id, mainFrame: main, userClicked: action.navigationType == .linkActivated) {
    case .stay: return .allow
    case .deny: return .cancel
    case .askToOpen(let url):
      let a = NSAlert()
      a.messageText = "Open \(url.host ?? "this link") in your browser?"
      a.informativeText = url.absoluteString
      a.addButton(withTitle: "Open")
      a.addButton(withTitle: "Cancel")
      if a.runModal() == .alertFirstButtonReturn { Platform.open(url) }
      return .cancel
    }
  }

  /// window.open and target=_blank: never a new web view.
  func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction,
               windowFeatures: WKWindowFeatures) -> WKWebView? { nil }

  func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
    let a = NSAlert()
    a.messageText = info.title
    a.informativeText = String(message.prefix(500))
    a.runModal()
  }

  func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
    let a = NSAlert()
    a.messageText = info.title
    a.informativeText = String(message.prefix(500))
    a.addButton(withTitle: "OK")
    a.addButton(withTitle: "Cancel")
    return a.runModal() == .alertFirstButtonReturn
  }

  /// Camera, microphone: never.
  func webView(_ webView: WKWebView, requestMediaCapturePermissionFor origin: WKSecurityOrigin, initiatedByFrame frame: WKFrameInfo,
               type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}

/// Text for a chat's composer from elsewhere ("Edit Before Sending" of a widget's result).
struct ComposerDraft {
  let chatId: Int64
  let text: String
}

extension Notification.Name {
  /// A ComposerDraft: the chat's composer takes the text.
  static let suslikDraft = Notification.Name("suslik.draft")
}

extension NSColor {
  /// "#RRGGBB" in sRGB.
  var hexString: String {
    guard let c = usingColorSpace(.sRGB) else { return "#007aff" }
    return String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
  }
}
