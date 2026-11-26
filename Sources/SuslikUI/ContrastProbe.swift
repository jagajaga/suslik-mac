import SwiftUI

private struct ContrastProbeFrame: ViewModifier {
  public let name: String?
  @Environment(\.contrastProbe) private var probe

  public func body(content: Content) -> some View {
    if let probe, let name {
      content.background(GeometryReader { g in
        Color.clear.onAppear { probe.frames[name] = g.frame(in: .global) }
          .onChange(of: g.frame(in: .global)) { _, f in probe.frames[name] = f }
          // Gone from the window (another tab, a state that no longer shows it): not measured where it was.
          .onDisappear { probe.frames[name] = nil }
      })
    } else {
      content
    }
  }
}

/// Where the words to measure were laid out (`.contrastProbe(name)`), for `--captures connections`: each piece's frame
/// in its window's content, from the top left. Nothing is recorded outside the captures (no probe in the environment).
@MainActor public final class ContrastProbe {
  public var frames: [String: CGRect] = [:]
  public init() {}
}

extension EnvironmentValues {
  @Entry public var contrastProbe: ContrastProbe?
}

extension View {
  /// Records this piece's frame for TextContrast when a capture asks (ContrastProbe); nothing otherwise.
  public func contrastProbe(_ name: String?) -> some View { modifier(ContrastProbeFrame(name: name)) }
}

