import SwiftUI
import SuslikKit


/// A round picture with an emoji or initials on a colour, for rows and headers.
public struct Badge: View {
  public let text: String
  public let color: String
  public var size: CGFloat = 32
  public var emoji: Bool = false
  public var body: some View {
    ZStack {
      if emoji {
        Badge.tile(size).fill((Color(hex: color) ?? .gray).opacity(0.22))
        Text(text).font(.system(size: size * 0.52))
      } else {
        Circle().fill(Color(hex: color) ?? .gray)
        Text(text).font(.system(size: size * 0.38, weight: .semibold)).foregroundStyle(.white)
      }
    }
    .frame(width: size, height: size)
  }

  /// The shape of an emoji badge of [size] (a stack of them rings each in this shape: `selectionStackIcon(in:)`).
  public static func tile(_ size: CGFloat) -> RoundedRectangle { RoundedRectangle(cornerRadius: size * 0.26, style: .continuous) }

  /// A stable colour for a person or voice id.
  public static func color(_ id: String) -> String {
    let h = id.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
    return MeetingLook.colors[Int(h % UInt32(MeetingLook.colors.count))]
  }

  public init(text: String, color: String, size: CGFloat = 32, emoji: Bool = false) {
    self.text = text
    self.color = color
    self.size = size
    self.emoji = emoji
  }
}

public struct MeetingRow: View {
  public let recording: Recording
  public let summary: String?

  public var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Badge(text: recording.emoji, color: MeetingLook.colors[recording.accent], size: 36, emoji: true)
      VStack(alignment: .leading, spacing: 2) {
        HStack(alignment: .firstTextBaseline) {
          Text(recording.displayTitle).font(.headline).lineLimit(1)
          Spacer(minLength: 4)
          Text(When.listTime(recording)).font(.caption).foregroundStyle(.secondary)
        }
        HStack(alignment: .top) {
          Text(line).font(.subheadline).foregroundStyle(recording.failed ? AnyShapeStyle(SecretsBadge.badText) : AnyShapeStyle(.secondary)).lineLimit(2)
          Spacer(minLength: 4)
          Text(recording.length).font(.caption).monospacedDigit().foregroundStyle(.tertiary)
        }
      }
    }
    .padding(.vertical, 4)
  }

  private var line: String {
    if !recording.done || recording.failed { return recording.statusText }
    if let s = summary, !s.isEmpty { return s }
    return recording.statusText
  }

  public init(recording: Recording, summary: String?) {
    self.recording = recording
    self.summary = summary
  }
}
