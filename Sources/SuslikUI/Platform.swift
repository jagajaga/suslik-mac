import SwiftUI
import CoreText
import SuslikKit
#if os(macOS)
import AppKit
#else
import UIKit
import UniformTypeIdentifiers
import AVFoundation
import AuthenticationServices
#endif

// The few places the two apps differ under a shared screen: opening a link, the device's name, colours that follow the
// light and dark look, and what the host app hands the screens (the demo flag, where a key is set). A shared screen
// calls these and never AppKit or UIKit itself (scripts/check_shared_ui.py).

/// What the host app says about this run, set once at launch.
@MainActor public enum AppRun {
  /// The in-process demo backend (`--demo`): no Keychain, no Secure Enclave prompts.
  public static var demo = false
}

public enum Platform {
  /// Opens [url]: the app's own links (suslik://) in the app, through [openOwnLink]; anything else in the system's
  /// handler (the browser, Telegram, a file's app).
  ///
  /// An own link is never handed to the system. The system gives it straight back to this app as a URL to open, and
  /// SwiftUI answered that with one more main window: a click on a workspace file in a reply ("supplier-calls.csv",
  /// owner) opened a second window with the chat list instead of the file.
  @MainActor public static func open(_ url: URL) {
    if isOwnLink(url) { openOwnLink?(url); return }
    openInSystem(url)
  }

  /// Whether [url] is one of the app's own links (suslik://…, any case).
  public static func isOwnLink(_ url: URL) -> Bool { AppIdentity.current.isOwnLink(url) }

  /// Where the app's own links go: set at launch by each app (the Mac's DeepLinks, the iPhone's model).
  @MainActor public static var openOwnLink: ((URL) -> Void)?

  /// The system's handler for a link that is not ours. Tests replace it to see what would have left the app.
  @MainActor public static var openInSystem: (URL) -> Void = { url in
    #if os(macOS)
    NSWorkspace.shared.open(url)
    #else
    UIApplication.shared.open(url)
    #endif
  }

  /// SwiftUI's link handling for a view tree: own links in the app, the rest to the system (SwiftUI's own default
  /// would hand an own link to the system too).
  @MainActor public static var openURLAction: OpenURLAction {
    OpenURLAction { url in
      guard isOwnLink(url) else { return .systemAction }
      open(url)
      return .handled
    }
  }

  /// Whether an app on this device opens [url] (Telegram's tg:// links).
  @MainActor public static func canOpen(_ url: URL) -> Bool {
    #if os(macOS)
    NSWorkspace.shared.urlForApplication(toOpen: url) != nil
    #else
    UIApplication.shared.canOpenURL(url)
    #endif
  }

  /// The system's emoji picker over the focused field: the Mac's Emoji & Symbols palette. The iPhone has none of its
  /// own (its keyboard has the emoji), so a sheet offers the button only where this says so.
  public static var hasEmojiPalette: Bool {
    #if os(macOS)
    true
    #else
    false
    #endif
  }

  @MainActor public static func showEmojiPalette() {
    #if os(macOS)
    DispatchQueue.main.async { NSApp.orderFrontCharacterPalette(nil) }
    #endif
  }

  /// [text] on the pasteboard, replacing what was there.
  @MainActor public static func copy(_ text: String) {
    #if os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(text, forType: .string)
    #else
    UIPasteboard.general.string = text
    #endif
  }

  /// This device as the server lists it: "Mac · Alex's MacBook Pro", "iPhone · Alex's iPhone".
  @MainActor public static var deviceName: String {
    #if os(macOS)
    "Mac · " + (Host.current().localizedName ?? "Suslik for macOS")
    #else
    "iPhone · " + UIDevice.current.name
    #endif
  }

  /// The height of the window a sheet opens over (the Mac's main window), for a sheet that must fit in it; nil on the
  /// iPhone, whose sheets scroll by themselves.
  @MainActor public static var sheetParentHeight: CGFloat? {
    #if os(macOS)
    (NSApp.mainWindow ?? NSApp.windows.first { $0.isVisible && $0.sheetParent == nil })?.frame.height
    #else
    nil
    #endif
  }

  /// Posted when the app is in front again (back from the browser's sign-in, say).
  @MainActor public static var didBecomeActive: Notification.Name {
    #if os(macOS)
    NSApplication.didBecomeActiveNotification
    #else
    UIApplication.didBecomeActiveNotification
    #endif
  }

  /// A copy's sign-in may be finished by pasting the address the browser shows: on the Mac (its browser is any); the
  /// iPhone's sign-in window has no address to copy, so its catch is the only way.
  public static var canPasteSignIn: Bool {
    #if os(macOS)
    true
    #else
    false
    #endif
  }

  /// The Option key is held (a Mac's ⌥-click); never on the iPhone.
  @MainActor public static var optionKeyDown: Bool {
    #if os(macOS)
    NSEvent.modifierFlags.contains(.option)
    #else
    false
    #endif
  }

  /// The Shift key is held (⇧Return steps back in a find bar); never on the iPhone.
  @MainActor public static var shiftKeyDown: Bool {
    #if os(macOS)
    NSEvent.modifierFlags.contains(.shift)
    #else
    false
    #endif
  }

  /// Sound is about to play on purpose (Read Aloud): on the iPhone it plays with the silent switch on and over other
  /// audio, as a spoken answer should; the Mac has nothing to set up.
  @MainActor public static func startPlayback() {
    #if os(iOS)
    // Live listening in the room keeps its own recording session: played through that, not taken from it.
    let session = AVAudioSession.sharedInstance()
    guard session.category != .playAndRecord, session.category != .record else { return }
    try? session.setCategory(.playback, mode: .spokenAudio)
    try? session.setActive(true)
    #endif
  }

  /// A voice message is about to be recorded: the iPhone's audio is set up to record and play, unless Live already
  /// records in the room (the message then records through its session). True when it was set up here, and
  /// [stopRecording] gives it back afterwards. The Mac has nothing to set up.
  @MainActor public static func startRecording() -> Bool {
    #if os(iOS)
    let session = AVAudioSession.sharedInstance()
    guard session.category != .playAndRecord, session.category != .record else { return false }
    do {
      try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker])
      try session.setActive(true)
      return true
    } catch { return false }
    #else
    return false
    #endif
  }

  /// The recording [startRecording] set up is over: other apps' sound comes back.
  @MainActor public static func stopRecording() {
    #if os(iOS)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio)
    #endif
  }

  /// The accent colour as "#RRGGBB" in sRGB (a widget's theme).
  @MainActor public static var accentHex: String {
    #if os(macOS)
    guard let c = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return "#007aff" }
    return String(format: "#%02x%02x%02x", Int(c.redComponent * 255), Int(c.greenComponent * 255), Int(c.blueComponent * 255))
    #else
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    guard UIColor.tintColor.resolvedColor(with: UITraitCollection.current).getRed(&r, green: &g, blue: &b, alpha: &a) else { return "#007aff" }
    return String(format: "#%02x%02x%02x", Int(max(0, min(1, r)) * 255), Int(max(0, min(1, g)) * 255), Int(max(0, min(1, b)) * 255))
    #endif
  }

  /// "Mac" or "iPhone": the words "This Mac" / "this iPhone" in shared screens.
  public static var deviceKind: String {
    #if os(macOS)
    "Mac"
    #else
    "iPhone"
    #endif
  }
}

#if os(macOS)
public typealias PlatformColor = NSColor
#else
public typealias PlatformColor = UIColor
#endif

extension PlatformColor {
  /// 0xRRGGBB in sRGB.
  static func rgb(_ v: UInt32) -> PlatformColor {
    let r = CGFloat(v >> 16 & 0xFF) / 255, g = CGFloat(v >> 8 & 0xFF) / 255, b = CGFloat(v & 0xFF) / 255
    #if os(macOS)
    return NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    #else
    return UIColor(red: r, green: g, blue: b, alpha: 1)
    #endif
  }

  /// Second-rank text: AppKit's secondaryLabelColor, UIKit's secondaryLabel.
  static var secondaryWords: PlatformColor {
    #if os(macOS)
    .secondaryLabelColor
    #else
    .secondaryLabel
    #endif
  }
}

extension Color {
  /// [light] (0xRRGGBB, sRGB) in the light look, [dark] in the dark one.
  static func tone(_ light: UInt32, dark: PlatformColor) -> Color {
    let r = CGFloat(light >> 16 & 0xFF) / 255, g = CGFloat(light >> 8 & 0xFF) / 255, b = CGFloat(light & 0xFF) / 255
    #if os(macOS)
    let l = NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    return Color(nsColor: NSColor(name: nil) { $0.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : l })
    #else
    let l = UIColor(red: r, green: g, blue: b, alpha: 1)
    return Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : l })
    #endif
  }

  /// The system's separator line colour.
  static var separatorLine: Color {
    #if os(macOS)
    Color(nsColor: .separatorColor)
    #else
    Color(uiColor: .separator)
    #endif
  }

  /// A quiet fill behind a block of a reply (code, a table): UIKit's secondary background on the iPhone; on the Mac a
  /// faint tint of the text colour, which also holds in a picture drawn in the light look (MessagePicture).
  static var quietFill: Color {
    #if os(macOS)
    Color.primary.opacity(0.06)
    #else
    Color(uiColor: .secondarySystemBackground)
    #endif
  }

  /// The page under a message drawn as a picture (MessagePicture): the iPhone's background; white on the Mac, whose
  /// picture is always drawn in the light look.
  static var pictureBackground: Color {
    #if os(macOS)
    Color.white
    #else
    Color(uiColor: .systemBackground)
    #endif
  }

  /// The system's second-rank text colour.
  static var secondaryText: Color {
    #if os(macOS)
    Color(nsColor: .secondaryLabelColor)
    #else
    Color(uiColor: .secondaryLabel)
    #endif
  }

  /// The system's orange, pink, indigo and teal: AppKit's on the Mac (on the live panel's glass SwiftUI's own are drawn
  /// without their colour), UIKit's on the iPhone.
  public static var systemOrange: Color {
    #if os(macOS)
    Color(nsColor: .systemOrange)
    #else
    Color(uiColor: .systemOrange)
    #endif
  }

  public static var systemPink: Color {
    #if os(macOS)
    Color(nsColor: .systemPink)
    #else
    Color(uiColor: .systemPink)
    #endif
  }

  public static var systemIndigo: Color {
    #if os(macOS)
    Color(nsColor: .systemIndigo)
    #else
    Color(uiColor: .systemIndigo)
    #endif
  }

  public static var systemTeal: Color {
    #if os(macOS)
    Color(nsColor: .systemTeal)
    #else
    Color(uiColor: .systemTeal)
    #endif
  }
}

extension EnvironmentValues {
  /// Opens the key [name] where it is set (the Mac: Settings ▸ Secrets ▸ API Keys); nil where the app has no such page.
  @Entry public var openSecret: ((String) -> Void)? = nil
}

#if os(macOS)
public typealias PlatformImage = NSImage
#else
public typealias PlatformImage = UIImage
#endif

extension PlatformImage {
  /// [cg] at [scale] pixels a point.
  static func of(_ cg: CGImage, scale: CGFloat) -> PlatformImage {
    #if os(macOS)
    NSImage(cgImage: cg, size: NSSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale))
    #else
    UIImage(cgImage: cg, scale: scale, orientation: .up)
    #endif
  }

  /// The picture in the file at [url], nil when it is none.
  static func read(_ url: URL) -> PlatformImage? {
    #if os(macOS)
    NSImage(contentsOf: url)
    #else
    UIImage(contentsOfFile: url.path)
    #endif
  }

  /// An empty picture [points] square.
  static func blank(_ points: CGFloat) -> PlatformImage {
    #if os(macOS)
    NSImage(size: NSSize(width: points, height: points))
    #else
    UIImage()
    #endif
  }
}

extension Image {
  init(platformImage: PlatformImage) {
    #if os(macOS)
    self.init(nsImage: platformImage)
    #else
    self.init(uiImage: platformImage)
    #endif
  }
}

extension View {
  /// A choice among several (the sources to import, a checklist card's items): a checkbox on the Mac, a round check
  /// mark on the iPhone, as Reminders ticks (it has no checkboxes).
  @ViewBuilder func choiceToggle() -> some View {
    #if os(macOS)
    toggleStyle(.checkbox)
    #else
    toggleStyle(CheckMarkToggle())
    #endif
  }

  /// A date in a form: the Mac's field, the iPhone's compact button.
  @ViewBuilder func fieldDatePicker() -> some View {
    #if os(macOS)
    datePickerStyle(.field)
    #else
    datePickerStyle(.compact)
    #endif
  }
}

extension View {
  /// A sheet's width: fixed on the Mac (a sheet is as wide as its content), the screen's on the iPhone.
  @ViewBuilder func sheetWidth(_ points: CGFloat) -> some View {
    #if os(macOS)
    frame(width: points)
    #else
    frame(maxWidth: .infinity, alignment: .leading).modifier(SheetHeight())
    #endif
  }

  /// The iPhone's half-height sheet, the only one there is (SheetGuardTests): half the screen, pulled up to all of it
  /// unless it can't [grow], and drawn on the solid background a whole sheet has. The system's glass let the page
  /// through: a blue button under it was a blue smear behind Cancel and the title.
  @ViewBuilder public func halfSheet(whole: Bool = false, grows: Bool = true) -> some View {
    #if os(iOS)
    presentationDetents(whole ? [.large] : grows ? [.medium, .large] : [.medium]).presentationBackground(Color.textPage)
    #else
    self
    #endif
  }

  /// A server address field: the iPhone's URL keyboard, no capitals.
  @ViewBuilder func urlField() -> some View {
    #if os(iOS)
    keyboardType(.URL).textInputAutocapitalization(.never)
    #else
    self
    #endif
  }

  /// A user name: no capitals, no corrections.
  @ViewBuilder func plainField() -> some View {
    #if os(iOS)
    textInputAutocapitalization(.never).autocorrectionDisabled()
    #else
    self
    #endif
  }

  /// An amount of money: the iPhone's decimal pad.
  @ViewBuilder func amountField() -> some View {
    #if os(iOS)
    keyboardType(.decimalPad)
    #else
    self
    #endif
  }

  /// A one-time code: the number pad.
  @ViewBuilder func codeField() -> some View {
    #if os(iOS)
    keyboardType(.numberPad)
    #else
    self
    #endif
  }
}

/// A screen's content that scrolls on the iPhone (the keyboard covers half of it) and stays centred in the Mac's
/// window.
struct PhoneScroll<Content: View>: View {
  @ViewBuilder let content: Content
  var body: some View {
    #if os(iOS)
    ScrollView { content.frame(maxWidth: .infinity) }.scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
    #else
    VStack { content }
    #endif
  }
}

#if os(iOS)
/// The iPhone's tick: a circle that fills with a check mark, the label beside it; the whole row is the target.
struct CheckMarkToggle: ToggleStyle {
  func makeBody(configuration: Configuration) -> some View {
    Button { configuration.isOn.toggle() } label: {
      HStack(alignment: .firstTextBaseline, spacing: 10) {
        Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
          .font(.title3)
          .foregroundStyle(configuration.isOn ? Color.accentColor : Color.secondary)
          .accessibilityHidden(true)
        configuration.label.frame(maxWidth: .infinity, alignment: .leading)
      }
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .accessibilityAddTraits(configuration.isOn ? .isSelected : [])
  }
}
#endif

extension View {
  /// A state's mark and word side by side, close: the Mac's title-and-icon label; on the iPhone the same, without the
  /// wide icon column UIKit's label keeps for lists.
  @ViewBuilder func badgeLabel() -> some View {
    #if os(macOS)
    labelStyle(.titleAndIcon)
    #else
    labelStyle(TightLabel())
    #endif
  }
}

#if os(iOS)
struct TightLabel: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 5) { configuration.icon; configuration.title }
  }
}
#endif

// MARK: - A key on screen (feature: settings.backups)

/// What protects a key while it is on screen and on the clipboard (the Backups page's key sheet): the only place the
/// key sheet touches AppKit or UIKit.
public enum KeyGuard {
  /// How long a copied key stays on the clipboard.
  public static let clipboardSeconds: TimeInterval = 60

  #if os(macOS)
  /// The pasteboard types a copied key carries besides its text: concealed and transient (nspasteboard.org), so
  /// clipboard managers neither show nor keep it.
  public static let concealed = NSPasteboard.PasteboardType("org.nspasteboard.ConcealedType")
  public static let transient = NSPasteboard.PasteboardType("org.nspasteboard.TransientType")

  /// [text] on this Mac's pasteboard only (never Universal Clipboard), marked concealed and transient, and cleared after
  /// a minute when nothing else was copied since.
  @MainActor public static func copy(_ text: String, to pb: NSPasteboard = .general) {
    pb.prepareForNewContents(with: .currentHostOnly)
    pb.writeObjects([item(text)])
    let ours = pb.changeCount
    DispatchQueue.main.asyncAfter(deadline: .now() + clipboardSeconds) {
      if pb.changeCount == ours { pb.clearContents() }
    }
  }

  /// What goes on the pasteboard: the text, marked concealed and transient.
  static func item(_ text: String) -> NSPasteboardItem {
    let item = NSPasteboardItem()
    item.setString(text, forType: .string)
    item.setString("", forType: concealed)
    item.setString("", forType: transient)
    return item
  }
  #else
  /// The options a copied key is put on the pasteboard with: this iPhone only (never Universal Clipboard), gone after
  /// a minute.
  public static func copyOptions(now: Date = Date()) -> [UIPasteboard.OptionsKey: Any] {
    [.localOnly: true, .expirationDate: now.addingTimeInterval(clipboardSeconds)]
  }

  @MainActor public static func copy(_ text: String) {
    UIPasteboard.general.setItems([[UTType.utf8PlainText.identifier: text]], options: copyOptions())
  }
  #endif
}

#if os(macOS)
/// Put in a view, it keeps the window that shows it out of screenshots, screen recording and screen sharing
/// (`sharingType = .none`): the key sheet's own window.
public struct NoCaptureWindow: NSViewRepresentable {
  public init() {}
  public func makeNSView(context: Context) -> NSView { Marker() }
  public func updateNSView(_ v: NSView, context: Context) { v.window?.sharingType = .none }

  final class Marker: NSView {
    override func viewDidMoveToWindow() {
      super.viewDidMoveToWindow()
      window?.sharingType = .none
    }
  }
}
#else
/// The iPhone has no way to leave a view out of a screenshot: the sheet blanks the key while the screen is captured
/// (SwiftUI's `isSceneCaptured`) and hides it after a screenshot (this notification).
public enum ScreenshotNotice {
  public static let name = UIApplication.userDidTakeScreenshotNotification
}
#endif

// feature: settings.backups
/// Where a copy's sign-in page opens: the Mac's default browser; on the iPhone a sign-in window over the app
/// (ASWebAuthenticationSession), which is closed once this device caught the answer. [closed] is told when he closed
/// the window himself.
@MainActor public final class SignInBrowser: NSObject {
  #if os(iOS)
  private var session: ASWebAuthenticationSession?
  #endif
  private var opened = false

  public override init() { super.init() }

  public func open(_ url: URL, closed: @escaping @MainActor () -> Void) {
    opened = true
    #if os(macOS)
    Platform.openInSystem(url)
    #else
    // The page never comes back to a link of ours: the answer goes to this device's catch (localhost), and this
    // window is closed then.
    let s = ASWebAuthenticationSession(url: url, callback: .customScheme("suslik-copy")) { _, _ in Task { @MainActor in closed() } }
    s.presentationContextProvider = self
    session = s
    s.start()
    #endif
  }

  /// A sign-in that this device listens for, opened over the app: the iPhone's window (a new one each time); nil on the
  /// Mac, whose browser does not stop the app listening.
  public static func window() -> SignInWindow? {
    #if os(macOS)
    nil
    #else
    let b = SignInBrowser()
    return SignInWindow(open: { url, closed in b.open(url, closed: closed) }, close: { b.close() })
    #endif
  }

  /// The answer came: the iPhone's window closes; on the Mac the app comes to the front again.
  public func close() {
    guard opened else { return }
    opened = false
    #if os(macOS)
    NSApp.activate()
    #else
    let s = session
    session = nil
    s?.cancel()
    #endif
  }
}

#if os(iOS)
extension SignInBrowser: ASWebAuthenticationPresentationContextProviding {
  public nonisolated func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    MainActor.assumeIsolated {
      UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }
  }
}
#endif

// MARK: the graph canvas (GraphCanvas)

/// The graph canvas's colours and fonts: the system's, resolved for the light or the dark look. The Mac's are the ones
/// its AppKit canvas drew with (the text background, the control accent, AppKit's system font); the iPhone's their
/// UIKit counterparts.
@MainActor enum GraphPlatform {
  static let slots: [PlatformColor] = [.systemBlue, .systemOrange, .systemGreen, .systemPink, .systemPurple, .systemTeal, .systemYellow, .systemBrown]

  private static var resolved: [String: CGColor] = [:]

  /// [ink] as a colour in the look, sRGB.
  static func color(_ ink: GraphInk, dark: Bool) -> CGColor {
    let key = "\(ink)|\(dark)"
    if let c = resolved[key] { return c }
    let c: CGColor
    switch ink {
    case .mix(let a, let b, let f):
      let x = rgba(color(a, dark: dark)), y = rgba(color(b, dark: dark))
      let k = CGFloat(f)
      c = CGColor(srgbRed: x[0] * (1 - k) + y[0] * k, green: x[1] * (1 - k) + y[1] * k, blue: x[2] * (1 - k) + y[2] * k, alpha: x[3] * (1 - k) + y[3] * k)
    default:
      c = resolve(base(ink), dark: dark)
    }
    if resolved.count > 400 { resolved = [:] }
    resolved[key] = c
    return c
  }

  private static func base(_ ink: GraphInk) -> PlatformColor {
    switch ink {
    case .slot(let i): return slots.indices.contains(i) ? slots[i] : .systemGray
    #if os(macOS)
    case .background: return .textBackgroundColor
    case .label: return .labelColor
    case .secondary: return .secondaryLabelColor
    case .tertiary: return .tertiaryLabelColor
    case .accent: return .controlAccentColor
    case .link: return .linkColor
    case .card: return .windowBackgroundColor
    case .separator: return .separatorColor
    #else
    case .background: return .systemBackground
    case .label: return .label
    case .secondary: return .secondaryLabel
    case .tertiary: return .tertiaryLabel
    case .accent: return .tintColor
    case .link: return .link
    case .card: return .secondarySystemBackground
    case .separator: return .separator
    #endif
    case .mix: return .systemGray
    }
  }

  private static func resolve(_ c: PlatformColor, dark: Bool) -> CGColor {
    #if os(macOS)
    var out = c.cgColor
    NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
      out = (c.usingColorSpace(.sRGB) ?? c).cgColor
    }
    return out
    #else
    return c.resolvedColor(with: UITraitCollection(userInterfaceStyle: dark ? .dark : .light)).cgColor
    #endif
  }

  private static func rgba(_ c: CGColor) -> [CGFloat] {
    let s = c.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil) ?? c
    let p = s.components ?? [0, 0, 0, 1]
    return p.count >= 4 ? Array(p.prefix(4)) : p.count == 2 ? [p[0], p[0], p[0], p[1]] : [0, 0, 0, 1]
  }
}

/// The canvas's fonts as CoreText fonts (measured and drawn off the same objects). Thread-safe: fonts are immutable.
enum GraphFonts {
  nonisolated(unsafe) static let label = make(11, semibold: false)
  nonisolated(unsafe) static let strong = make(12, semibold: true)

  static func font(_ f: GraphFont) -> CTFont {
    switch f {
    case .label, .caption: label
    case .strong, .title: strong
    }
  }

  private static func make(_ size: CGFloat, semibold: Bool) -> CTFont {
    #if os(macOS)
    return NSFont.systemFont(ofSize: size, weight: semibold ? .semibold : .regular) as CTFont
    #else
    let base = CTFontCreateUIFontForLanguage(.system, size, nil) ?? CTFontCreateWithName("Helvetica" as CFString, size, nil)
    guard semibold else { return base }
    let traits = [kCTFontTraitsAttribute as String: [kCTFontWeightTrait as String: UIFont.Weight.semibold.rawValue]] as CFDictionary
    let d = CTFontDescriptorCreateCopyWithAttributes(CTFontCopyFontDescriptor(base), traits)
    return CTFontCreateWithFontDescriptor(d, size, nil)
    #endif
  }
}

extension Color {
  /// The page a document is read on (a code block opened whole): AppKit's text background, UIKit's system background.
  static var textPage: Color {
    #if os(macOS)
    Color(nsColor: .textBackgroundColor)
    #else
    Color(uiColor: .systemBackground)
    #endif
  }
}

#if os(iOS)
/// A sheet is half the screen high while all it says fits there above its button, else at its whole height: "Send the
/// parts I can answer" hid what is left out of the answer below its edge. Once whole it stays so (it doesn't jump back
/// when a line goes).
private struct SheetHeight: ViewModifier {
  @State private var whole = false
  func body(content: Content) -> some View {
    content.halfSheet(whole: whole).onPreferenceChange(SheetNeeds.self) { if $0 > Self.half { whole = true } }
  }

  /// What a half-height sheet shows on this phone: half its screen, less the gap the system leaves under it.
  static var half: CGFloat {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    return (scene?.screen.bounds.height ?? 0) / 2 - 8
  }
}

/// The height the standard sheet (SecretsSheet) needs to show all it says, its bars with it. Not what is out of sight
/// now: a sheet on its way up has no height yet.
struct SheetNeeds: PreferenceKey {
  static let defaultValue: CGFloat = 0
  static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}
#endif
