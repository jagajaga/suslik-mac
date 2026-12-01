import SwiftUI
import SuslikKit

// feature: meetings.upload
/// A recording this device is sending, above the meetings (Android's upload row): its name, a progress bar and how
/// much has gone; a failed one says why, with Try Again. Both apps.
public struct UploadRow: View {
  public let item: MeetingUploads.Item
  public var retry: () -> Void
  public var cancel: () -> Void

  public init(item: MeetingUploads.Item, retry: @escaping () -> Void, cancel: @escaping () -> Void) {
    self.item = item
    self.retry = retry
    self.cancel = cancel
  }

  private var failure: String? { if case .failed(let why) = item.state { why } else { nil } }

  public var body: some View {
    HStack(alignment: .top, spacing: 10) {
      ZStack {
        Badge.tile(36).fill((failure == nil ? Color.accentColor : Color.red).opacity(0.18))
        Image(systemName: failure == nil ? "arrow.up" : "exclamationmark")
          .font(.system(size: 15, weight: .semibold))
          .foregroundStyle(failure == nil ? Color.accentColor : Color.red)
      }
      .frame(width: 36, height: 36)
      VStack(alignment: .leading, spacing: 4) {
        HStack(alignment: .firstTextBaseline) {
          Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
          Spacer(minLength: 4)
          Button(action: cancel) { Image(systemName: "xmark.circle.fill").foregroundStyle(.tertiary) }
            .buttonStyle(.borderless)
            .help(failure == nil ? "Stop this upload" : "Remove")
            .accessibilityLabel(failure == nil ? "Stop Upload" : "Remove")
        }
        if let failure {
          Text(failure).font(.subheadline).foregroundStyle(.red).lineLimit(2)
          Button("Try Again", action: retry).buttonStyle(.borderless).font(.subheadline)
        } else {
          ProgressView(value: item.state == .hashing ? nil : item.fraction)
            .progressViewStyle(.linear)
            .controlSize(.small)
          Text(item.state == .hashing ? String(localized: "Preparing…") : MeetingUploads.amount(item) + " · " + String(localized: "Uploading"))
            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
        }
      }
    }
    .padding(.vertical, 4)
    .accessibilityElement(children: .contain)
  }
}
