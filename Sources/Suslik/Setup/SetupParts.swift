import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import SuslikKit
import SuslikUI

// feature: setup.local_mac
// The setup screens are made of these pieces and nothing else draws a box, a notice or a step mark
// (SetupGuardTests): SetupCard holds a screen's content, SetupStepRow is one step, SetupNotice is a note or a warning.

/// The one container of every setup screen.
struct SetupCard<Content: View>: View {
  var title: String?
  @ViewBuilder var content: Content

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      if let title { Text(title).font(.headline) }
      content
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(16)
    .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(Color(nsColor: .controlBackgroundColor)))
    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color(nsColor: .separatorColor)))
  }
}

/// A note (info) or a warning, as a tinted band with a mark.
struct SetupNotice: View {
  enum Kind { case info, warning }
  let kind: Kind
  let text: String

  private var tint: Color { kind == .warning ? .orange : .blue }

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 10) {
      Image(systemName: kind == .warning ? "exclamationmark.triangle" : "info.circle")
        .foregroundStyle(tint).font(.body.weight(.semibold))
      Text(text).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
    }
    .font(.callout)
    .padding(12)
    .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(tint.opacity(kind == .warning ? 0.16 : 0.10)))
    .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(tint.opacity(kind == .warning ? 0.55 : 0.25)))
    .setupFrame(kind == .warning ? "notice-warning" : "notice-info")
    .accessibilityElement(children: .combine)
  }
}

/// One step: a mark for its state, its title, and the time it took.
struct SetupStepRow: View {
  let step: SetupStep
  let title: String
  var detail: String?

  var body: some View {
    HStack(spacing: 10) {
      mark.frame(width: 20, height: 20)
      VStack(alignment: .leading, spacing: 2) {
        Text(title).foregroundStyle(step.state == .pending ? Color.secondary : Color.primary)
        if let detail { Text(detail).font(.caption).foregroundStyle(.secondary) }
      }
      Spacer(minLength: 8)
      if let took { Text(took).font(.callout.monospacedDigit()).foregroundStyle(.secondary) }
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder private var mark: some View {
    switch step.state {
    case .done: Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).imageScale(.large)
    case .running: ProgressView().controlSize(.small)
    case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(.red).imageScale(.large)
    case .pending: Image(systemName: "circle.dashed").foregroundStyle(.secondary).imageScale(.large)
    }
  }

  /// "8 s", "1 min 4 s": only for a step that has finished.
  static func duration(_ seconds: TimeInterval) -> String {
    let s = max(0, Int(seconds.rounded()))
    return s < 60 ? "\(s) s" : "\(s / 60) min \(s % 60) s"
  }

  private var took: String? {
    guard step.state == .done || step.state == .failed, let a = step.started, let b = step.finished else { return nil }
    return Self.duration(b.timeIntervalSince(a))
  }
}

/// A screen: its content scrolls, its buttons stay at the bottom of the window.
struct SetupScreen<Content: View, Footer: View>: View {
  @ViewBuilder var content: Content
  @ViewBuilder var footer: Footer

  var body: some View {
    VStack(spacing: 0) {
      ScrollView {
        VStack(alignment: .leading, spacing: 16) { content }
          .frame(maxWidth: 620, alignment: .leading)
          .padding(.horizontal, 24).padding(.vertical, 20)
          .frame(maxWidth: .infinity)
      }
      if Footer.self != EmptyView.self {
        Divider()
        HStack(spacing: 12) { footer }
          .padding(.horizontal, 24).padding(.vertical, 14)
          .setupFrame("setup-footer")
          .frame(maxWidth: 620 + 48, alignment: .trailing)
          .frame(maxWidth: .infinity)
      }
    }
  }
}
