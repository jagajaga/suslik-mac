import SwiftUI
import SuslikKit

// feature: updates
/// This app's warning about its own updates ("This Mac is 34 versions behind."), with Install the update and, when the
/// updater may not manage it, Download (the disk image). The same banner as every other thing Suslik says above a list
/// (SuggestionBanner): at the top of Settings ▸ Updates and above the chat list.
public struct UpdateWarningBanner: View {
  let warning: UpdateHealth.Warning
  let install: (() -> Void)?
  let download: URL?
  /// Settings ▸ Updates, from the banner above the chat list (nil on that page itself).
  var details: (() -> Void)? = nil
  @Environment(\.openURL) private var openURL

  public init(warning: UpdateHealth.Warning, install: (() -> Void)?, download: URL?, details: (() -> Void)? = nil) {
    self.warning = warning; self.install = install; self.download = download; self.details = details
  }

  public var body: some View {
    SuggestionBanner(icon: "exclamationmark.arrow.circlepath", title: warning.title, detail: warning.detail, detailLines: 4) {
      if let install { Button("Install the Update", action: install).buttonStyle(.borderedProminent) }
      if warning.offersDownload, let download { Button("Download") { openURL(download) } }
      if let details { Button("Details", action: details) }
    }
    .accessibilityIdentifier("updates.warning")
  }
}
