import CryptoKit
import Foundation

/// A bot mini-app attached to a reply: `message.widget` is its small JSON (gateway widgets.js `widgetView`); the HTML is
/// fetched when it is shown (GET /api/v1/chats/:id/widgets/:widgetId).
public struct WidgetInfo: Hashable, Sendable, Identifiable {
  public var id: String
  public var title: String
  /// Preferred inline height in points (the gateway clamps it to 120...1200); nil for the app's default.
  public var height: Int?
  public var sha256: String
  public var media: CardGallery?

  public init(id: String, title: String, height: Int? = nil, sha256: String = "") {
    self.id = id; self.title = title; self.height = height; self.sha256 = sha256
  }

  public init?(_ json: JSONValue?) {
    guard let json, let id = json["id"]?.string, !id.isEmpty else { return nil }
    self.id = id
    title = json["title"]?.string ?? "Widget"
    if case .number(let h)? = json["height"] { height = Int(h) } else { height = nil }
    sha256 = json["sha256"]?.string ?? ""
    if let value = json["media"], let data = try? JSONEncoder().encode(value) {
      media = try? JSONDecoder().decode(CardGallery.self, from: data)
    }
  }

  public static let defaultHeight = 320
  public var inlineHeight: Int { min(1200, max(120, height ?? WidgetInfo.defaultHeight)) }
}

/// The sandbox rules of a widget's page (the Android app's sus WidgetPolicy, word for word where it can be), without
/// WebKit so tests pin them. The document is bot-generated and may carry untrusted content: no network, no files, no
/// storage but its own, and nothing it does reaches the chat without the owner's click.
public enum WidgetPolicy {
  /// The scheme the page is served from (WKURLSchemeHandler); nothing else loads.
  public static let scheme = "suslik-widget"

  /// Sent as a response header, so nothing in the document can weaken it. `sandbox` without allow-same-origin gives the
  /// page an opaque origin (no cookies, storage or caches of its own or any other widget's).
  public static let csp = [
    "default-src 'none'", "script-src 'unsafe-inline'", "style-src 'unsafe-inline'", "img-src data: blob:", "font-src data:",
    "media-src data: blob:", "connect-src 'none'", "frame-src 'none'", "child-src 'none'", "worker-src 'none'", "object-src 'none'",
    "base-uri 'none'", "form-action 'none'", "manifest-src 'none'", "webrtc 'block'", "require-trusted-types-for 'script'",
    "trusted-types default", "sandbox allow-scripts allow-forms",
  ].joined(separator: "; ")

  /// What a CSP does not cover: sensors, camera, microphone, location, clipboard...
  public static let permissions = [
    "accelerometer", "gyroscope", "magnetometer", "ambient-light-sensor", "camera", "microphone", "geolocation", "display-capture",
    "clipboard-read", "clipboard-write", "payment", "usb", "serial", "bluetooth", "hid", "midi", "publickey-credentials-get",
    "screen-wake-lock", "xr-spatial-tracking",
  ].map { "\($0)=()" }.joined(separator: ", ")

  /// The widget's own address: a host of its own from a hash, so an id can't shape it.
  public static func documentURL(_ widgetId: String) -> URL {
    let hex = SHA256.hash(data: Data(widgetId.utf8)).map { String(format: "%02x", $0) }.joined()
    return URL(string: "\(scheme)://w\(hex.prefix(32))/")!
  }

  public enum Navigation: Equatable, Sendable { case stay, askToOpen(URL), deny }

  /// A navigation the page attempts. It never leaves the page: its own document may reload; an http(s) link the owner
  /// clicked opens in the browser once he confirms; everything else (file:, javascript:, data:, script redirects,
  /// sub-frames) is refused.
  public static func navigation(_ url: URL?, widgetId: String, mainFrame: Bool, userClicked: Bool) -> Navigation {
    guard let url else { return .deny }
    var bare = URLComponents(url: url, resolvingAgainstBaseURL: false)
    bare?.fragment = nil
    if bare?.url == documentURL(widgetId) { return mainFrame ? .stay : .deny }
    guard mainFrame, userClicked, let link = externalLink(url) else { return .deny }
    return .askToOpen(link)
  }

  /// The address the owner is asked about: http(s) with a real host and no user:password@ disguise, else nil.
  public static func externalLink(_ url: URL) -> URL? {
    guard url.absoluteString.count <= 2048, let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
          let host = url.host, !host.isEmpty, url.user == nil, url.password == nil else { return nil }
    return url
  }

  public static let maxSend = 1000

  /// What suslik.send may offer: trimmed, not empty, not longer than the gateway takes; nil when it can't be offered.
  public static func sendText(_ text: String) -> String? {
    let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
    return t.isEmpty || t.count > maxSend ? nil : t
  }

  /// The theme variables (the same names as Android's and the gateway's link page) in the Mac's colours.
  public static func themeCSS(dark: Bool, accent: String) -> String {
    let v = dark
      ? "--bg:#1e1e1e;--surface:#2a2a2a;--card:#2c2c2e;--text:#f2f2f7;--muted:#98989d;--border:#3a3a3c;--accent:\(accent);--accent-fg:#ffffff;--ok:#30d158;--warn:#ffd60a;--danger:#ff453a"
      : "--bg:#ffffff;--surface:#f5f5f7;--card:#ffffff;--text:#1d1d1f;--muted:#6e6e73;--border:#d2d2d7;--accent:\(accent);--accent-fg:#ffffff;--ok:#28a745;--warn:#c98a00;--danger:#d70015"
    return "html:root{color-scheme:\(dark ? "dark" : "light");\(v)}"
      + "html,body{background:transparent;color:var(--text);font:13px/1.4 -apple-system,BlinkMacSystemFont,'Helvetica Neue',sans-serif}"
  }

  /// The page: our head before anything of the bot's (after a doctype, to keep standards mode).
  public static func compose(_ html: String, themeCSS: String, dark: Bool, saved: [String: String]) -> String {
    let head = "<meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\">"
      + "<style>\(themeCSS.replacingOccurrences(of: "</", with: "<\\/"))</style><script>\(bootstrap(dark: dark, saved: saved))</script>"
    // A declarative shadow root is parsed before any script could see into it, and it can hide a frame; a link element
    // resolves its name the moment it is parsed (dns-prefetch, preconnect).
    var safe = html.replacingOccurrences(of: "shadowrootmode", with: "data-no-shadow", options: [.caseInsensitive, .regularExpression])
    safe = safe.replacingOccurrences(of: "<(?:[\\w.-]+:)?link", with: "<x-link", options: [.caseInsensitive, .regularExpression])
    if let r = safe.range(of: "^(?:\u{FEFF}|\\s|<!--[\\s\\S]*?-->)*<!doctype[^>]*>", options: [.caseInsensitive, .regularExpression]) {
      return String(safe[..<r.upperBound]) + head + String(safe[r.upperBound...])
    }
    return "<!doctype html>" + head + safe
  }

  /// Runs at document start in every frame (WKUserScript) and first in the page: what no header closes. WebRTC above
  /// all (STUN leaves whatever the CSP says), frames (a fresh copy of everything removed), battery and vibration.
  public static let guardScript = "(function(){'use strict';"
    + "var H=function(s){return String(s).replace(/<(?:[\\w.-]+:)?link/gi,'<x-link').replace(/shadowrootmode/gi,'data-no-shadow')};"
    + "try{if(window.trustedTypes&&!trustedTypes.defaultPolicy)trustedTypes.createPolicy('default',{createHTML:H,createScript:function(s){return s},createScriptURL:function(s){return s}})}catch(e){}"
    + "var L=function(n){n=String(n);return /(^|:)link$/i.test(n)?'x-link':n},ce=Document.prototype.createElement,cn=Document.prototype.createElementNS,dp=DOMParser.prototype.parseFromString;"
    + "Document.prototype.createElement=function(n,o){return ce.call(this,L(n),o)};"
    + "Document.prototype.createElementNS=function(u,n,o){return cn.call(this,u,L(n),o)};"
    + "DOMParser.prototype.parseFromString=function(t){return dp.call(this,t,'text/html')};"
    + "DOMImplementation.prototype.createDocument=function(){throw new TypeError('not in a widget')};"
    + "try{Object.defineProperty(window,'HTMLLinkElement',{value:undefined});Object.defineProperty(window,'XSLTProcessor',{value:undefined})}catch(e){}"
    + "['RTCPeerConnection','webkitRTCPeerConnection','RTCDataChannel','RTCSessionDescription','RTCIceCandidate','RTCIceTransport','RTCDtlsTransport','RTCSctpTransport','RTCRtpSender','RTCRtpReceiver','RTCRtpTransceiver','WebTransport','WebSocketStream']"
    + ".forEach(function(k){try{Object.defineProperty(window,k,{value:undefined})}catch(e){}});"
    + "try{delete Navigator.prototype.getBattery;delete Navigator.prototype.vibrate}catch(e){}"
    + "try{delete Element.prototype.setHTMLUnsafe;delete ShadowRoot.prototype.setHTMLUnsafe;delete Document.parseHTMLUnsafe;Document.prototype.write=function(){};Document.prototype.writeln=function(){}}catch(e){}"
    + "var F='iframe,frame,object,embed,fencedframe',MO=MutationObserver,as=Element.prototype.attachShadow;"
    + "function kill(n){if(n.nodeType!==1)return;if(n.matches(F)){n.remove();return}n.querySelectorAll(F).forEach(function(x){x.remove()});if(n.shadowRoot)watch(n.shadowRoot)}"
    + "function watch(r){new MO(function(l){l.forEach(function(m){m.addedNodes.forEach(kill)})}).observe(r,{childList:true,subtree:true})}"
    + "Element.prototype.attachShadow=function(o){var r=as.call(this,o);watch(r);return r};"
    + "watch(document);"
    + "})();"

  /// suslik.save/load/send over the WebKit message handler `suslik`. Loads are synchronous for the page (bot code reads
  /// them like localStorage), so the saved values come in with the page and saves update them in place as well as on
  /// this Mac. localStorage is the same store: the opaque origin has none.
  static func bootstrap(dark: Bool, saved: [String: String]) -> String {
    let json = (try? JSONSerialization.data(withJSONObject: saved)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    let state = json.replacingOccurrences(of: "</", with: "<\\/").replacingOccurrences(of: "\u{2028}", with: "\\u2028")
      .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    return guardScript + "(function(){'use strict';"
      + "var h=window.webkit&&window.webkit.messageHandlers&&window.webkit.messageHandlers.suslik;var post=function(m){try{h&&h.postMessage(m)}catch(e){}};"
      + "var st=\(state);"
      + "var S=function(v){return typeof v==='string'?v:JSON.stringify(v)};"
      + "var save=function(k,v){k=String(k);if(v===null||v===undefined){delete st[k];post({op:'save',key:k,value:null})}else{st[k]=S(v);post({op:'save',key:k,value:st[k]})}};"
      + "var api={save:save,load:function(k){k=String(k);return k in st?st[k]:null},send:function(t){post({op:'send',text:String(t)})},theme:'\(dark ? "dark" : "light")'};"
      + "try{Object.defineProperty(window,'suslik',{value:Object.freeze(api)})}catch(e){}"
      + "var mem={};var store=function(get,set,del,keys){return{getItem:get,setItem:set,removeItem:del,clear:function(){keys().forEach(del)},key:function(i){return keys()[i]||null},get length(){return keys().length}}};"
      + "var lsKeys=function(){return Object.keys(st).filter(function(k){return k.indexOf('ls:')===0}).map(function(k){return k.slice(3)})};"
      + "var ls=store(function(k){k='ls:'+k;return k in st?st[k]:null},function(k,v){save('ls:'+k,String(v))},function(k){save('ls:'+k,null)},lsKeys);"
      + "var ss=store(function(k){return k in mem?mem[k]:null},function(k,v){mem[k]=String(v)},function(k){delete mem[k]},function(){return Object.keys(mem)});"
      + "try{Object.defineProperty(window,'localStorage',{value:ls})}catch(e){}try{Object.defineProperty(window,'sessionStorage',{value:ss})}catch(e){}"
      + "document.addEventListener('click',function(e){var a=e.target&&e.target.closest&&e.target.closest('a[target]');if(a)a.removeAttribute('target')},true);"
      + (dark ? "document.documentElement.classList.add('suslik-dark');" : "")
      + "var rh=function(){post({op:'height',value:Math.ceil(document.documentElement.scrollHeight)})};"
      + "addEventListener('load',rh);try{new ResizeObserver(rh).observe(document.documentElement)}catch(e){}"
      // His hand on the page: a new document waits then (WidgetPage in SuslikUI). Scrolling the chat over it is not one:
      // a wheel then scrolls nothing in here, and a finger that starts on the card gives a press, moves and a release
      // with no click. A drag of the page's own (a canvas, a slider it drew) is one: it keeps the touch from scrolling.
      + "var down=0,hand=0,tell=function(){if(!hand){hand=1;post({op:'touched'})}},on=function(e,f){addEventListener(e,f,{capture:true,passive:true})};"
      + "['click','input','keydown'].forEach(function(e){on(e,tell)});on('wheel',function(){down=1});"
      + "on('pointerdown',function(e){down=1;if(e.pointerType==='mouse'||e.target.nodeType===1&&getComputedStyle(e.target).touchAction==='none')tell()});"
      + "on('scroll',function(){if(down)tell()});addEventListener('touchmove',function(e){if(e.defaultPrevented)tell()},{passive:true});"
      + "})();"
  }
}

/// Where widgets' documents come from. Kept apart from `Backend`'s chat calls: all that showing a widget needs.
public protocol WidgetBackend: Sendable {
  /// A widget's HTML document (GET /api/v1/chats/:id/widgets/:widgetId).
  func widgetDocument(chatId: Int64, widgetId: String) async throws -> String
}

/// What a widget saved (suslik.save, its localStorage), per widget on this Mac: Application Support/Suslik/widgets.json.
public final class WidgetState: @unchecked Sendable {
  /// Per widget: enough for a game's state, not a way to fill the disk.
  public static let maxBytes = 256 * 1024
  private let url: URL?
  private let lock = NSLock()
  private var all: [String: [String: String]] = [:]

  public init(url: URL?) {
    self.url = url
    if let url, let d = try? Data(contentsOf: url), let saved = try? JSONDecoder().decode([String: [String: String]].self, from: d) { all = saved }
  }

  public func values(_ widgetId: String) -> [String: String] { lock.withLock { all[widgetId] ?? [:] } }

  /// Saves (or with nil removes) one value; false when the widget's state would grow past [maxBytes].
  @discardableResult public func save(_ widgetId: String, key: String, value: String?) -> Bool {
    let ok: Bool = lock.withLock {
      var v = all[widgetId] ?? [:]
      v[key] = value
      let size = v.reduce(0) { $0 + $1.key.utf8.count + $1.value.utf8.count }
      guard size <= WidgetState.maxBytes else { return false }
      all[widgetId] = v.isEmpty ? nil : v
      return true
    }
    if ok, let url {
      let snapshot = lock.withLock { all }
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      if let d = try? JSONEncoder().encode(snapshot) { try? d.write(to: url, options: .atomic) }
    }
    return ok
  }
}
