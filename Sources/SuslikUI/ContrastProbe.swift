import SwiftUI

private struct ContrastProbeFrame: ViewModifier {
  public let name: String?
  @Environment(\.contrastProbe) private var probe

  public func body(content: Content) -> some View { content.modifier(ProbeFrame(name: name, probe: probe)) }
}

private struct LayoutProbeFrame: ViewModifier {
  let name: String?
  @Environment(\.layoutProbe) private var probe

  func body(content: Content) -> some View { content.modifier(ProbeFrame(name: name, probe: probe)) }
}

private struct ProbeFrame: ViewModifier {
  let name: String?
  let probe: ContrastProbe?

  func body(content: Content) -> some View {
    if let probe, let name {
      content.background(GeometryReader { g in
        Color.clear.onAppear { probe.frames[name] = g.frame(in: .global) }
          .onChange(of: g.frame(in: .global)) { _, f in probe.frames[name] = f }
          // Gone from the window (another tab, a state that no longer shows it): not measured where it was.
          .onDisappear { probe.frames[name] = nil }
      })
      // Scrolled out of its scroll view (a long list's last row under a sheet's buttons): inside the window, but not
      // drawn there, so what is at its frame is not its words. Measured again once it is scrolled into view.
      .onScrollVisibilityChange(threshold: 0.5) { visible in
        if visible { probe.scrolledOut.remove(name) } else { probe.scrolledOut.insert(name) }
      }
    } else {
      content
    }
  }
}

/// Where the words to measure were laid out (`.contrastProbe(name)`), for `--captures connections`: each piece's frame
/// in its window's content, from the top left. Nothing is recorded outside the captures (no probe in the environment).
@MainActor public final class ContrastProbe {
  public var frames: [String: CGRect] = [:]
  /// Pieces their scroll view keeps out of sight: not measured (`frames` still holds where they would be).
  public var scrolledOut: Set<String> = []
  public init() {}

  /// The pieces to measure: laid out, and not scrolled out of sight.
  public var visibleFrames: [String: CGRect] { frames.filter { !scrolledOut.contains($0.key) } }
}

extension EnvironmentValues {
  @Entry public var contrastProbe: ContrastProbe?
  /// Where pieces that are not words to measure were laid out (a card's buttons, a "·" between parts), for layout
  /// tests: frames as `contrastProbe`'s, kept out of TextContrast.
  @Entry public var layoutProbe: ContrastProbe?
}

extension View {
  /// Records this piece's frame for TextContrast when a capture asks (ContrastProbe); nothing otherwise.
  public func contrastProbe(_ name: String?) -> some View { modifier(ContrastProbeFrame(name: name)) }
  /// Records this piece's frame for a layout test (`layoutProbe` in the environment); nothing otherwise.
  public func layoutProbe(_ name: String?) -> some View { modifier(LayoutProbeFrame(name: name)) }
}

