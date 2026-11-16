import SwiftUI

/// The chat's text size (the Android app's pinch and slider, sus PinchFont): View ▸ Bigger ⌘+, Smaller ⌘−, Actual
/// Size ⌘0, and a trackpad pinch in the chat. One scale for every message, kept across launches.
enum TextSize {
  static let key = "chatTextScale"
  static let range: ClosedRange<Double> = 0.8...2.0
  /// Safari's and Mail's steps.
  static let steps: [Double] = [0.8, 0.9, 1.0, 1.1, 1.2, 1.35, 1.5, 1.7, 2.0]

  static func bigger(_ s: Double) -> Double { steps.first { $0 > s + 0.001 } ?? range.upperBound }
  static func smaller(_ s: Double) -> Double { steps.last { $0 < s - 0.001 } ?? range.lowerBound }
  static func clamp(_ s: Double) -> Double { min(range.upperBound, max(range.lowerBound, s)) }
}

private struct ChatTextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
extension EnvironmentValues {
  var chatTextScale: CGFloat {
    get { self[ChatTextScaleKey.self] }
    set { self[ChatTextScaleKey.self] = newValue }
  }
}

// feature: chat.text_size
/// The View menu's text size items.
struct TextSizeCommands: Commands {
  @AppStorage(TextSize.key) private var scale = 1.0

  var body: some Commands {
    CommandGroup(after: .toolbar) {
      Divider()
      Button("Bigger") { scale = TextSize.bigger(scale) }
        .keyboardShortcut("+", modifiers: .command)
        .disabled(scale >= TextSize.range.upperBound)
      Button("Smaller") { scale = TextSize.smaller(scale) }
        .keyboardShortcut("-", modifiers: .command)
        .disabled(scale <= TextSize.range.lowerBound)
      Button("Actual Size") { scale = 1 }
        .keyboardShortcut("0", modifiers: .command)
        .disabled(scale == 1)
      Divider()
    }
  }
}

/// The chat's messages at the chosen size, with a trackpad pinch that changes it live and keeps it when the fingers lift.
struct ChatTextScaling: ViewModifier {
  @AppStorage(TextSize.key) private var scale = 1.0
  @State private var pinch: Double?

  func body(content: Content) -> some View {
    content
      .environment(\.chatTextScale, CGFloat(pinch ?? scale))
      .simultaneousGesture(
        MagnifyGesture()
          .onChanged { v in pinch = TextSize.clamp(scale * v.magnification) }
          .onEnded { v in scale = (TextSize.clamp(scale * v.magnification) * 20).rounded() / 20; pinch = nil })
  }
}
