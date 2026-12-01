import AppKit
import SwiftUI
import SuslikUI

// feature: settings.appearance
/// Light, dark or as the Mac is: kept across launches and given to every window, menu and panel at once
/// (`NSApp.appearance`), as Mail and Notes do. The Android app's theme pages are Telegram X's; on the Mac the system's
/// own looks are the themes.
enum AppAppearance: String, CaseIterable, Identifiable {
  case system, light, dark
  static let key = "appAppearance"

  var id: String { rawValue }

  var title: String {
    switch self {
    case .system: String(localized: "Automatic")
    case .light: String(localized: "Light")
    case .dark: String(localized: "Dark")
    }
  }

  var appearance: NSAppearance? {
    switch self {
    case .system: nil
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    }
  }

  static func stored(_ defaults: UserDefaults = .standard) -> AppAppearance {
    AppAppearance(rawValue: defaults.string(forKey: key) ?? "") ?? .system
  }

  /// Gives [look] to the whole app. A screenshot run keeps the look its `--appearance` asked for.
  @MainActor static func apply(_ look: AppAppearance = stored()) {
    guard LaunchOptions.current.appearance == nil else { return }
    NSApp.appearance = look.appearance
  }
}

/// Settings ▸ Appearance: the app's look, the chat's text size (the same scale as View ▸ Bigger / Smaller and the
/// pinch, TextSize) with a sample of a chat at that size, and the accent colour, which is the Mac's.
struct AppearanceSettings: View {
  /// The page's height: its content at 640 pt wide, with the sample at the largest text size, ends at 458 pt
  /// (AppearanceSettingsTests.thePageFitsItsContentAtTheLargestTextSize).
  static let height: CGFloat = 510

  @AppStorage(AppAppearance.key) private var look = AppAppearance.system
  @AppStorage(TextSize.key) private var scale = 1.0

  /// The slider's notch for the scale (a pinch may leave it between two: the nearest).
  private var step: Binding<Double> {
    Binding(get: { Double(TextSize.steps.indices.min { abs(TextSize.steps[$0] - scale) < abs(TextSize.steps[$1] - scale) } ?? 2) },
            set: { scale = TextSize.steps[max(0, min(TextSize.steps.count - 1, Int($0.rounded())))] })
  }

  var body: some View {
    Form {
      Section {
        Picker("Appearance", selection: $look) {
          ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.segmented)
      } footer: {
        Text("Automatic follows your Mac: light by day and dark at night when your Mac changes by itself.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section {
        LabeledContent("Text size") {
          HStack(spacing: 8) {
            Image(systemName: "textformat.size.smaller").foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: step, in: 0...Double(TextSize.steps.count - 1), step: 1)
              .frame(width: 200)
              .accessibilityValue(Text(scale.formatted(.percent.precision(.fractionLength(0)))))
            Image(systemName: "textformat.size.larger").foregroundStyle(.secondary).accessibilityHidden(true)
            Button("Actual Size") { scale = 1 }.disabled(scale == 1)
          }
        }
        ChatSample(scale: scale)
      } header: {
        Text("Chats")
      } footer: {
        Text("Also View ▸ Bigger (⌘+) and Smaller (⌘−), or pinch on the trackpad in a chat.")
          .font(.caption).foregroundStyle(.secondary)
      }
      Section {
        LabeledContent("Accent colour") {
          HStack(spacing: 8) {
            Circle().fill(Color.accentColor).frame(width: 12, height: 12).accessibilityHidden(true)
            Button("Change in System Settings…") {
              Platform.open(URL(string: "x-apple.systempreferences:com.apple.Appearance-Settings.extension")!)
            }
          }
        }
      } footer: {
        Text("Your messages, links and buttons use the accent colour you chose for your Mac.")
          .font(.caption).foregroundStyle(.secondary)
      }
    }
    .onChange(of: look) { _, new in AppAppearance.apply(new) }
  }
}

/// Two messages at the chosen size: one of his in the accent colour's bubble and Суслик's answer, as the chat draws them.
private struct ChatSample: View {
  let scale: Double

  private var font: Font { .system(size: MessageDocument.body.pointSize * scale) }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Spacer(minLength: 80)
        Text("What did Jan say about item 1?")
          .font(font).foregroundStyle(.white)
          .padding(.horizontal, 12).padding(.vertical, 7)
          .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
      }
      Text("He is in if it starts before March, and he wants to own part 2.")
        .font(font)
        .fixedSize(horizontal: false, vertical: true)
    }
    .padding(14)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Color.primary.opacity(0.08)))
    .accessibilityElement(children: .combine)
    .accessibilityLabel("Sample chat")
  }
}
