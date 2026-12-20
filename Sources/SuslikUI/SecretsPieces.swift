import SwiftUI
import SuslikKit
#if canImport(UIKit)
import UIKit
#endif

/// The one status mark of the Secrets pane: a symbol in the state's colour and a word ("Set", "Not set", "Linked",
/// "Required", "HIGH risk", a history import's "Importing"), as System Settings marks a state.
public struct SecretsBadge: View {
  /// busy: under way (a history import), in the accent colour.
  public enum Tone { case good, off, warn, bad, busy }
  public let text: String
  public let tone: Tone
  /// The name its words are measured by in `--captures` (TextContrast), when they are.
  public var probe: String?
  /// Its words may wrap (a source's state, "Imported once · not updated automatically", on a phone's narrow card);
  /// otherwise one line, its whole width.
  public var wraps = false

  public var body: some View {
    if wraps {
      // Whole where it fits; else broken only between its parts ("Added as you chat" / "always up to date"), never
      // inside a phrase; the last way wraps as words do.
      ViewThatFits(in: .horizontal) {
        label(text).lineLimit(1).fixedSize()
        if text.contains(" · ") { label(text.replacingOccurrences(of: " · ", with: "\n")).fixedSize() }
        label(text).lineLimit(3).fixedSize(horizontal: false, vertical: true)
      }
    } else {
      label(text).lineLimit(1).fixedSize()
    }
  }

  private func label(_ words: String) -> some View {
    Label {
      Text(words).foregroundStyle(tone == .bad ? SecretsBadge.badText : tone == .warn ? SecretsBadge.warnText : SecretsBadge.quietText)
        .contrastProbe(probe)
    } icon: {
      Image(systemName: symbol).foregroundStyle(color)
    }
    .font(.callout).badgeLabel()
  }

  /// The words in orange and red, darker in the light look: the system orange on a light form was 2.3:1, under WCAG's
  /// 4.5:1 (measured in `--captures connections`). In the dark look the system orange reads at 5.9:1 and stays; the
  /// system red read 4.4:1 on a sheet (Telegram's reason for a failed sign-in), so it is a lighter red there.
  public static let warnText = Color.tone(0xA85000, dark: .systemOrange)
  public static let badText = Color.tone(0xC4211A, dark: PlatformColor(red: 1, green: 0.42, blue: 0.4, alpha: 1))
  /// Second-rank words (what a row does, a hint, a footer): the system's secondary grey read 3.9:1 on a light form and
  /// sheet, under WCAG's 4.5:1 (measured in `--captures connections`); this one reads about 5:1, the dark look's as it was.
  public static let quietText = Color.tone(0x636363, dark: .secondaryWords)
  /// Words in green ("Suslik wrote this from your calendar", "Ready"): MemoryRow.green, a darker shade of it in the light
  /// look. The green itself read 2.25:1 on a light card (suslik-mac#115 review); this one reads about 6:1 there, the dark
  /// look's 5.6:1 as it was.
  public static let goodText = Color.tone(0x2A612B, dark: PlatformColor(MemoryRow.green))
  /// Words in amber (a device not confirmed yet, an answer that waits, a question that changed): MemoryRow.amber, a
  /// darker shade of it in the light look. The amber itself read under 2:1 on a light card; this one reads about 5.6:1
  /// there, the dark look's 7.4:1 as it was.
  public static let amberText = Color.tone(0x805010, dark: PlatformColor(MemoryRow.amber))
  /// Words in purple (what was filled in from his past answers): MemoryRow.purple, darker in the light look (about
  /// 5.7:1 on a light card, where the purple read 3.4:1) and lighter in the dark one (about 6:1 on a dark card, where
  /// it read 3.9:1).
  public static let purpleText = Color.tone(0x624B9D, dark: PlatformColor.rgb(0xAA96F0))


  private var symbol: String {
    switch tone {
    case .good: "checkmark.circle.fill"
    case .off: "circle.dashed"
    case .warn: "exclamationmark.circle.fill"
    case .bad: "exclamationmark.triangle.fill"
    case .busy: "arrow.down.circle.fill"
    }
  }

  private var color: Color {
    switch tone {
    case .good: .green
    case .off: .secondary
    case .warn: .orange
    case .bad: .red
    case .busy: .accentColor
    }
  }

  public init(text: String, tone: Tone, probe: String? = nil, wraps: Bool = false) {
    self.text = text
    self.tone = tone
    self.probe = probe
    self.wraps = wraps
  }
}

/// The one sheet layout of the pane: a title, what it is about, its fields, and Cancel + the action. [pinned] (nil: none)
/// stays in view over the content: on the iPhone a bar under the navigation bar that the content scrolls under (its
/// scroll edge effect carries on under the bar, as under the navigation bar); on the Mac it sits above the content.
public struct SecretsSheet<Content: View, Pinned: View>: View {
  public let title: String
  public var monospacedTitle: Bool = false
  public var width: CGFloat = 460
  /// nil: a sheet that only shows something (Done).
  public var action: String?
  public var canAct: Bool = true
  public var act: () -> Void = {}
  /// What the closing button says: in a sheet without an action "Done" unless given ("Cancel" while a sign-in runs);
  /// next to an action "Cancel" unless given ("Close" next to Start Again, once a sign-in failed).
  public var closeTitle: String?
  public let close: () -> Void
  /// What a sheet without an action and without [closeTitle] closes with: "Done" unless given ("OK").
  public var doneTitle: String?
  /// A step-by-step sheet's way back (its title and what it does): left of the buttons on the Mac, in the bottom bar on
  /// the iPhone.
  public var back: (String, () -> Void)?
  /// The iPhone: the action under the content, leaving the top bar to Cancel and the title (a long title next to a
  /// long action was cut to "Where…" on the iPhone SE). The Mac's buttons are at the bottom anyway.
  public var actionBelow = false
  @ViewBuilder public var content: Content
  public var pinned: Pinned?
  #if os(iOS)
  @Environment(\.dynamicTypeSize) private var typeSize
  @State private var needs: CGFloat = 0
  #endif

  public var body: some View {
    #if os(iOS)
    // The iPhone's sheet: a navigation bar with the title and the buttons, the content scrolling under it at the
    // screen's width (`width` is the Mac's). An action that leaves the title no room in the bar stays in view at the
    // bottom, the content scrolling under it ("Отправить то, на что можно ответить" was cut on every iPhone, and
    // "Задержано" next to "Всё равно отправить" was not there at all on the SE).
    GeometryReader { screen in
      stack(actionAtBottom: !actionBelow && action.map { !SheetBar.fits(title, between: closeTitle ?? String(localized: "Cancel"), and: $0, width: screen.size.width, at: typeSize) } ?? false)
    }
    .preference(key: SheetNeeds.self, value: needs)
    #else
    mac
    #endif
  }

  #if os(iOS)
  private func stack(actionAtBottom: Bool) -> some View {
    NavigationStack {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          content
          // Under the content, at the end of what it asks: a bottom bar would float over the last lines.
          if actionBelow, let action {
            Button(action: act) { Text(action).frame(maxWidth: .infinity) }
              .buttonStyle(.borderedProminent).controlSize(.large).disabled(!canAct).padding(.top, 4)
          }
        }
          .padding(20)
          // Under a pinned bar the bar's own margin is most of the gap.
          .padding(.top, pinned == nil ? 0 : -8)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .onScrollGeometryChange(for: CGFloat.self) { g in
        g.containerSize.width < 200 ? 0 : (g.contentSize.height + g.contentInsets.top + g.contentInsets.bottom).rounded()
      } action: { _, now in needs = now }
      // What scrolls under the title stops at a hard edge on the sheet's own background: under the soft one the label
      // "Черновик, для справки" showed through "Написать самому" (SheetGuardTests)
      .scrollEdgeEffectStyle(.hard, for: .top)
      .safeAreaBar(edge: .top, spacing: 0) {
        if let pinned {
          pinned.padding(.horizontal, 20).padding(.bottom, 10)
        }
      }
      .safeAreaBar(edge: .bottom, spacing: 0) {
        if actionAtBottom, let action {
          Button(action: act) { Text(action).frame(maxWidth: .infinity) }
            .buttonStyle(.borderedProminent).controlSize(.large).disabled(!canAct).padding(.horizontal, 20).padding(.vertical, 10)
        }
      }
      .navigationTitle(title)
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        // The title on up to two lines: a long one ("Copy of my backups in Google Drive") was cut on the iPhone SE.
        ToolbarItem(placement: .principal) {
          Text(title).font(monospacedTitle ? .headline.monospaced() : .headline).lineLimit(2).multilineTextAlignment(.center)
            .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            .dynamicTypeSize(...SheetBar.largest)
        }
        // At the bottom: the bar's top holds Close, the title and the action, and a small iPhone has no room for a
        // fourth (the guided Google setup's step titles were cut on the iPhone SE).
        if let back { ToolbarItem(placement: .bottomBar) { Button(back.0, action: back.1) } }
        if let action {
          ToolbarItem(placement: .cancellationAction) { Button(closeTitle ?? String(localized: "Cancel"), role: .cancel, action: close) }
          if !actionBelow, !actionAtBottom {
            ToolbarItem(placement: .confirmationAction) { Button(action, action: act).disabled(!canAct) }
          }
        } else if let closeTitle {
          ToolbarItem(placement: .cancellationAction) { Button(closeTitle, role: .cancel, action: close) }
        } else {
          ToolbarItem(placement: .confirmationAction) { Button(doneTitle ?? String(localized: "Done"), action: close) }
        }
      }
    }
  }
  #else
  private var mac: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title).font(monospacedTitle ? .headline.monospaced() : .headline).lineLimit(2)
      if let pinned { pinned }
      content
      HStack {
        if let back { Button(back.0, action: back.1) }
        Spacer()
        if let action {
          Button(closeTitle ?? String(localized: "Cancel"), role: .cancel, action: close).keyboardShortcut(.cancelAction)
          Button(action, action: act).keyboardShortcut(.defaultAction).disabled(!canAct)
        } else if let closeTitle {
          Button(closeTitle, role: .cancel, action: close).keyboardShortcut(.cancelAction)
        } else {
          Button(doneTitle ?? String(localized: "Done"), action: close).keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(20)
    .frame(width: width)
  }
  #endif

  public init(title: String, monospacedTitle: Bool = false, width: CGFloat = 460, action: String? = nil, canAct: Bool = true, act: @escaping () -> Void = {}, closeTitle: String? = nil, doneTitle: String? = nil, close: @escaping () -> Void, back: (String, () -> Void)? = nil, actionBelow: Bool = false, pinned: Pinned?, @ViewBuilder content: () -> Content) {
    self.title = title
    self.monospacedTitle = monospacedTitle
    self.width = width
    self.action = action
    self.canAct = canAct
    self.act = act
    self.closeTitle = closeTitle
    self.close = close
    self.doneTitle = doneTitle
    self.back = back
    self.actionBelow = actionBelow
    self.content = content()
    self.pinned = pinned
  }
}

extension SecretsSheet where Pinned == EmptyView {
  public init(title: String, monospacedTitle: Bool = false, width: CGFloat = 460, action: String? = nil, canAct: Bool = true, act: @escaping () -> Void = {}, closeTitle: String? = nil, doneTitle: String? = nil, close: @escaping () -> Void, back: (String, () -> Void)? = nil, actionBelow: Bool = false, @ViewBuilder content: () -> Content) {
    self.init(title: title, monospacedTitle: monospacedTitle, width: width, action: action, canAct: canAct, act: act, closeTitle: closeTitle,
              doneTitle: doneTitle, close: close, back: back, actionBelow: actionBelow, pinned: nil, content: content)
  }
}

#if os(iOS)
/// The top bar of an iPhone's sheet: whether a title, on its two lines, has room between the closing button and the action.
public enum SheetBar {
  /// A bar's title grows this far with the text size, as the system's own does not at all.
  public static let largest = DynamicTypeSize.xLarge

  public static func fits(_ title: String, between close: String, and action: String, width: CGFloat, at size: DynamicTypeSize) -> Bool {
    let traits = UITraitCollection(preferredContentSizeCategory: UIContentSizeCategory(min(size, largest)))
    let font = UIFont.preferredFont(forTextStyle: .headline, compatibleWith: traits)
    func wide(_ s: String) -> CGFloat { (s as NSString).size(withAttributes: [.font: font]).width }
    // a button is its word and 16 pt on each side, 16 pt from the sheet's edge, the title 8 pt from both
    let room = width - 2 * 16 - (wide(close) + 32) - (wide(action) + 32) - 2 * 8
    guard room > 0, title.split(separator: " ").allSatisfy({ wide(String($0)) <= room }) else { return false }
    let box = (title as NSString).boundingRect(with: CGSize(width: room, height: .greatestFiniteMagnitude), options: .usesLineFragmentOrigin,
                                               attributes: [.font: font], context: nil)
    return box.height < 2.5 * font.lineHeight
  }
}
#endif
