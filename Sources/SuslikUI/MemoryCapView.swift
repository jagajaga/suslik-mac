import SwiftUI
import SuslikKit

// feature: memory.page
/// Memory ▸ Your Cap…: the cap the import may use, set from the app (the owner's "in memory let me control cap in
/// apps"). A subscription's share of the week (the setup's choices, or his own whole percent); an API key's whole
/// dollars a day or a month. As he changes it, the time left at it; Save applies it at once. One of the Settings sheets'
/// look (SecretsSheet).
public struct MemoryCapSheet: View {
  @State public var editor: MemoryCapEditor
  /// After Save: the import's status is read again (its cap and time left are the new ones).
  public var saved: () -> Void = {}
  public let close: () -> Void

  /// The segmented choice standing for "his own percent".
  private static let custom = -1.0

  public var body: some View {
    SecretsSheet(title: String(localized: "Your Cap"), action: String(localized: "Save"), canAct: editor.canSave,
                 act: { Task { if await editor.commit() { saved(); close() } } }, close: close) {
      VStack(alignment: .leading, spacing: 14) {
        Text(editor.cap.mode == .subscription
             ? "How much of your subscription's weekly limit the import may use. The rest stays yours."
             : "How much the import may spend on your API key. It pauses when the cap is reached and goes on in the next day or month.")
          .font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
          .contrastProbe("cap blurb")
        if editor.cap.mode == .subscription { shares } else { dollars }
        if let p = editor.problem {
          Text(Self.words(p, editor.cap)).font(.callout).foregroundStyle(SecretsBadge.badText).contrastProbe("cap problem")
        }
        effect
        if let f = editor.failure {
          Text(f).font(.callout).foregroundStyle(SecretsBadge.badText).fixedSize(horizontal: false, vertical: true)
        }
      }
    }
  }

  // MARK: the value

  private var shares: some View {
    VStack(alignment: .leading, spacing: 10) {
      Picker("Share of the week", selection: Binding<Double>(
        get: { if case .preset(let s) = editor.field { s } else { Self.custom } },
        set: { $0 == Self.custom ? editor.pickCustom() : editor.pick($0) })) {
        ForEach(editor.cap.shares, id: \.self) { s in Text(MemoryImportStatus.percent(s)).tag(s) }
        Text("Other").tag(Self.custom)
      }
      .pickerStyle(.segmented).labelsHidden().fixedSize()
      if editor.field == .custom {
        HStack(spacing: 6) {
          TextField("", text: $editor.text).frame(width: 56).multilineTextAlignment(.trailing)
            .accessibilityLabel(Text("Percent of the week"))
          Text("% of your weekly limit").foregroundStyle(SecretsBadge.quietText).contrastProbe("cap percent unit")
        }
      }
    }
  }

  private var dollars: some View {
    HStack(spacing: 8) {
      Text("$").foregroundStyle(SecretsBadge.quietText)
      TextField("", text: $editor.text).frame(width: 80).multilineTextAlignment(.trailing)
        .accessibilityLabel(Text("Dollars"))
      Picker("Per", selection: Binding<MemoryImport.Period>(get: { editor.period }, set: { editor.pick($0) })) {
        ForEach(editor.cap.periods, id: \.self) { p in Text(p == .day ? "a day" : "a month").tag(p) }
      }
      .pickerStyle(.segmented).labelsHidden().fixedSize()
    }
  }

  // MARK: its effect

  /// The time left now and at the value picked, as the value changes.
  @ViewBuilder private var effect: some View {
    let now = editor.cap.seconds(at: editor.cap.cap)
    GraphCard(padding: 10) {
      Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 6) {
        GridRow {
          Text("Now").foregroundStyle(SecretsBadge.quietText).contrastProbe("cap now label")
          Text(now.map(MemoryImportStatus.timeLeft) ?? String(localized: "time left is not known yet"))
            .monospacedDigit().contrastProbe("cap now")
        }
        GridRow {
          Text("At this cap").foregroundStyle(SecretsBadge.quietText).contrastProbe("cap new label")
          Text(editor.seconds.map(MemoryImportStatus.timeLeft) ?? (now == nil ? String(localized: "time left is not known yet") : "—"))
            .fontWeight(.semibold).monospacedDigit().contrastProbe("cap new")
        }
      }
      .font(.callout)
    }
  }

  public static func words(_ p: MemoryCap.Problem, _ cap: MemoryCap) -> String {
    switch p {
    case .wrongKind, .notWhole:
      cap.mode == .subscription ? String(localized: "A whole percent, from 1 to 99.") : String(localized: "Whole dollars, from 1.")
    case .tooLow, .tooHigh:
      cap.mode == .subscription ? String(localized: "A whole percent, from 1 to 99.")
        : String(localized: "From $1 to $\(Int(cap.max)).")
    }
  }

  public init(editor: MemoryCapEditor, saved: @escaping () -> Void = {}, close: @escaping () -> Void) {
    _editor = State(initialValue: editor)
    self.saved = saved
    self.close = close
  }
}
