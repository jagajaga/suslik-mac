import SwiftUI
import SuslikKit

// feature: updates
/// Settings ▸ Updates: the server's version and whether a newer one is out (GET /api/v1/updates), what each release
/// after it brings (or, up to date, what the running one brought), and this app's version with the newer build the
/// server offers. A server without the call says so and the app's version still shows.
///
/// Built from the shared pieces of Settings (ConnectorRowLayout rows, SecretsBadge states, the standard grouped Form),
/// as Settings ▸ Connections is.
public struct UpdatesSettings: View {
  let backend: Backend
  let appSymbol: String
  let appVersion: String
  let appBuild: String?
  let checkForUpdates: (() -> Void)?
  let canCheck: Bool

  @State private var phase: Phase = .loading

  enum Phase: Equatable {
    case loading
    /// nil: a server older than the call (404).
    case loaded(UpdatesInfo?)
    case failed(String)
  }

  /// [checkForUpdates]: the app's own updater (Sparkle on the Mac), nil where the app has none.
  public init(backend: Backend, appSymbol: String, appVersion: String, appBuild: String?, checkForUpdates: (() -> Void)? = nil,
              canCheck: Bool = false) {
    self.backend = backend; self.appSymbol = appSymbol; self.appVersion = appVersion; self.appBuild = appBuild
    self.checkForUpdates = checkForUpdates; self.canCheck = canCheck
  }

  public var body: some View {
    Form {
      switch phase {
      case .loading:
        Section("Server") {
          HStack { ProgressView().controlSize(.small); Text("Loading…").foregroundStyle(SecretsBadge.quietText) }
        }
      case .failed(let message):
        Section("Server") {
          HStack {
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(SecretsBadge.quietText)
            Spacer()
            Button("Try Again") { Task { await load() } }
          }
        }
      case .loaded(let info):
        if let server = info?.server {
          serverSection(server)
          releases(server)
        } else {
          Section("Server") {
            Label("This server doesn't report updates yet.", systemImage: "info.circle").foregroundStyle(SecretsBadge.quietText)
          }
        }
      }
      appSection
    }
    .formStyle(.grouped)
    .task { await load() }
  }

  private func load() async {
    if case .failed = phase { phase = .loading }
    do { phase = .loaded(try await backend.updates()) }
    catch { phase = .failed((error as? GatewayError)?.message ?? error.localizedDescription) }
  }

  // MARK: Server

  private func serverSection(_ s: UpdatesInfo.Server) -> some View {
    Section {
      ConnectorRowLayout(symbol: "server.rack", title: running(s), badge: Self.badge(s.state), probe: "updates server") {
        EmptyView()
      } below: {
        if let line = Self.checkedLine(s) {
          Text(line).font(.callout).foregroundStyle(SecretsBadge.quietText).fixedSize(horizontal: false, vertical: true)
            .contrastProbe("updates checked")
        }
      }
    } header: {
      Text("Server")
    } footer: {
      if !s.updateNow.available, let detail = s.updateNow.detail, !detail.isEmpty {
        Text(detail).font(.caption).foregroundStyle(SecretsBadge.quietText).contrastProbe("updates detail")
      }
    }
  }

  private func running(_ s: UpdatesInfo.Server) -> String {
    if s.running == "untagged" {
      return s.commit.map { String(localized: "Running build \($0)") } ?? String(localized: "Running a build between releases")
    }
    return String(localized: "Running \(s.running)")
  }

  static func badge(_ state: UpdatesInfo.Server.State) -> (text: String, tone: SecretsBadge.Tone) {
    switch state {
    case .updateAvailable: (String(localized: "Update available"), .busy)
    case .upToDate: (String(localized: "Up to date"), .good)
    case .neverChecked: (String(localized: "Not checked yet"), .off)
    case .checkFailed: (String(localized: "Couldn't check"), .warn)
    }
  }

  /// "Latest v1.3.0 · checked 3 hr. ago"; what the server could not find out, said instead.
  static func checkedLine(_ s: UpdatesInfo.Server, now: Date = Date()) -> String? {
    let checked = s.checkedAt.map { t -> String in
      let d = Date(timeIntervalSince1970: t)
      return now.timeIntervalSince(d) < 90 ? String(localized: "checked just now")
        : String(localized: "checked \(d.formatted(.relative(presentation: .numeric, unitsStyle: .abbreviated)))")
    }
    switch s.state {
    case .neverChecked: return String(localized: "Your server checks for new releases once a day. It hasn't checked yet.")
    case .checkFailed:
      let last = checked.map { String(localized: "Last \($0).") } ?? ""
      return [String(localized: "Your server couldn't reach the list of releases."), last].filter { !$0.isEmpty }.joined(separator: " ")
    case .updateAvailable, .upToDate:
      guard let latest = s.latest else { return checked.map { $0.prefix(1).uppercased() + $0.dropFirst() } }
      return [String(localized: "Latest \(latest)"), checked].compactMap { $0 }.joined(separator: " · ")
    }
  }

  // MARK: Releases

  @ViewBuilder private func releases(_ s: UpdatesInfo.Server) -> some View {
    if !s.changes.isEmpty {
      ForEach(s.changes) { r in
        ReleaseSection(release: r, title: String(localized: "What's New in \(r.version)"))
      }
    } else if let current = s.current, !current.isEmpty {
      ReleaseSection(release: current, title: String(localized: "In \(current.version)"))
    }
  }

  // MARK: This app

  private var appSection: some View {
    // The server offers builds of the Mac app only (the iPhone's come from the App Store).
    #if os(macOS)
    let newer: String? = if case .loaded(let info?) = phase { info.newerMac(than: appVersion, build: appBuild) } else { nil }
    #else
    let newer: String? = nil
    #endif
    return Section {
      ConnectorRowLayout(symbol: appSymbol, title: String(localized: "Version \(appVersion)"),
                         badge: newer.map { (String(localized: "Version \($0) is available"), SecretsBadge.Tone.busy) }, probe: "updates app") {
        if let checkForUpdates { Button("Check for Updates") { checkForUpdates() }.disabled(!canCheck) }
      } below: {
        EmptyView()
      }
    } header: {
      Text("This App")
    }
  }
}

/// One release: its version and day, then its New, Fixed and Security lines, each kind a row with its symbol.
struct ReleaseSection: View {
  let release: UpdatesInfo.Release
  let title: String

  var body: some View {
    Section {
      kind("sparkles", String(localized: "New"), release.new)
      kind("wrench.and.screwdriver", String(localized: "Fixed"), release.fixed)
      kind("lock.shield", String(localized: "Security"), release.security)
    } header: {
      HStack(alignment: .firstTextBaseline) {
        Text(title)
        Spacer()
        if let day = release.day {
          Text(day.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: TimeZone(identifier: "UTC") ?? .current)))
            .fontWeight(.regular).foregroundStyle(SecretsBadge.quietText)
        }
      }
    }
  }

  @ViewBuilder private func kind(_ symbol: String, _ name: String, _ lines: [String]) -> some View {
    if !lines.isEmpty {
      ConnectorRowLayout(symbol: symbol, title: name, probe: "release \(release.version) \(name)") {
        EmptyView()
      } below: {
        VStack(alignment: .leading, spacing: 4) {
          ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
            HStack(alignment: .firstTextBaseline, spacing: 6) {
              Text(verbatim: "•").font(.callout).foregroundStyle(SecretsBadge.quietText).accessibilityHidden(true)
              Text(line).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
          }
        }
      }
    }
  }
}
