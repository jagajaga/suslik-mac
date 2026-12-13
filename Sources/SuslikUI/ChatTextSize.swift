import SwiftUI

// feature: chat.text_size
/// The chat's text size (the Android app's pinch and slider, sus PinchFont), one scale for every message, kept on this
/// device across launches. The Mac: View ▸ Bigger ⌘+, Smaller ⌘−, Actual Size ⌘0, a trackpad pinch in the chat and
/// Settings ▸ Appearance. The iPhone: a two-finger pinch in the chat and Settings ▸ Appearance. The same steps on both.
public enum TextSize {
  public static let key = "chatTextScale"
  public static let range: ClosedRange<Double> = 0.8...2.0
  /// Safari's and Mail's steps.
  public static let steps: [Double] = [0.8, 0.9, 1.0, 1.1, 1.2, 1.35, 1.5, 1.7, 2.0]

  public static func bigger(_ s: Double) -> Double { steps.first { $0 > s + 0.001 } ?? range.upperBound }
  public static func smaller(_ s: Double) -> Double { steps.last { $0 < s - 0.001 } ?? range.lowerBound }
  public static func clamp(_ s: Double) -> Double { min(range.upperBound, max(range.lowerBound, s)) }

  /// The step nearest to [s] (a pinch can leave the scale between two), as an index into [steps].
  public static func nearestStep(_ s: Double) -> Int {
    steps.indices.min { abs(steps[$0] - s) < abs(steps[$1] - s) } ?? 2
  }

  /// The body text's size at each Dynamic Type size (points, Apple's table): what the iPhone draws its messages at.
  public static var typePoints: [(size: DynamicTypeSize, points: Double)] {
    [(.xSmall, 14), (.small, 15), (.medium, 16), (.large, 17), (.xLarge, 19), (.xxLarge, 21), (.xxxLarge, 23),
     (.accessibility1, 28), (.accessibility2, 33), (.accessibility3, 40), (.accessibility4, 47), (.accessibility5, 53)]
  }

  /// The Dynamic Type size nearest to [scale] times the text size the device is set to ([base]): the iPhone's chat
  /// draws its messages with the system's text styles, so the scale picks the size they are drawn at.
  public static func typeSize(_ scale: Double, base: DynamicTypeSize) -> DynamicTypeSize {
    let from = typePoints.first { $0.size == base }?.points ?? 17
    let want = from * scale
    return typePoints.min { abs($0.points - want) < abs($1.points - want) }?.size ?? base
  }
}

private struct ChatTextScaleKey: EnvironmentKey { static let defaultValue: CGFloat = 1 }
public extension EnvironmentValues {
  /// The chat text size's scale the messages under it are drawn at (TextSize).
  var chatTextScale: CGFloat {
    get { self[ChatTextScaleKey.self] }
    set { self[ChatTextScaleKey.self] = newValue }
  }
}

/// The chat's messages at the chosen size, with a pinch that changes it live and keeps it when the fingers lift.
public struct ChatTextScaling: ViewModifier {
  @AppStorage(TextSize.key) private var scale = 1.0
  @State private var pinch: Double?
  @Environment(\.dynamicTypeSize) private var base
  /// A size shown whatever he chose (the captures'), nil for his own.
  let fixed: Double?

  public init(fixed: Double? = nil) { self.fixed = fixed }

  public func body(content: Content) -> some View {
    let shown = pinch ?? fixed ?? scale
    content
      .environment(\.chatTextScale, CGFloat(shown))
      #if os(iOS)
      // The iPhone's messages use the system's text styles: the scale picks their Dynamic Type size.
      .dynamicTypeSize(TextSize.typeSize(shown, base: base))
      #endif
      .simultaneousGesture(
        MagnifyGesture()
          .onChanged { v in pinch = TextSize.clamp(scale * v.magnification) }
          .onEnded { v in scale = (TextSize.clamp(scale * v.magnification) * 20).rounded() / 20; pinch = nil })
  }
}

/// The chat text size's slider on its steps, with Actual Size (both apps' Settings ▸ Appearance).
public struct TextSizeSlider: View {
  @AppStorage(TextSize.key) private var scale = 1.0
  /// The slider's own width (the Mac's settings row), nil to take the room there is.
  let width: CGFloat?

  public init(width: CGFloat? = nil) { self.width = width }

  /// The slider's notch for the scale (a pinch may leave it between two: the nearest).
  private var step: Binding<Double> {
    Binding(get: { Double(TextSize.nearestStep(scale)) },
            set: { scale = TextSize.steps[max(0, min(TextSize.steps.count - 1, Int($0.rounded())))] })
  }

  public var body: some View {
    HStack(spacing: 8) {
      Image(systemName: "textformat.size.smaller").foregroundStyle(.secondary).accessibilityHidden(true)
      Slider(value: step, in: 0...Double(TextSize.steps.count - 1), step: 1)
        .frame(width: width)
        .accessibilityLabel("Text size")
        .accessibilityValue(Text(scale.formatted(.percent.precision(.fractionLength(0)))))
      Image(systemName: "textformat.size.larger").foregroundStyle(.secondary).accessibilityHidden(true)
      Button("Actual Size") { scale = 1 }
        .disabled(scale == 1)
        #if os(iOS)
        // In a Form row a plain button takes the whole row's taps (the slider's too).
        .buttonStyle(.borderless)
        #endif
    }
  }
}
