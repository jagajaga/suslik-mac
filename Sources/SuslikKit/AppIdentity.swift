import Foundation

/// Which app this is: Suslik, or Suslik Exp, the experimental channel's app (built from the `experimental` branch,
/// docs/EXPERIMENTAL.md). Suslik Exp is installed beside Suslik and signed in to another server, so the two share
/// nothing on one Mac or iPhone: its bundle id is Suslik's plus `.exp` (scripts/bundle.sh with SUSLIK_EXP=1, the
/// iPhone project's SUSLIK_BUNDLE_SUFFIX), which gives it its own defaults, notifications and login item, and every
/// name the app keeps something under outside those comes from here: the Keychain items, the Application Support and
/// Caches folders, the local server's VM folder, the temporary folders, the link scheme.
public struct AppIdentity: Sendable, Equatable {
  /// Suslik Exp.
  public let exp: Bool

  public init(exp: Bool) { self.exp = exp }

  /// The app a bundle id names: Suslik Exp's ends in `.exp`; anything else (a test runner, `swift run`) is Suslik.
  public init(bundleID: String?) { exp = bundleID?.hasSuffix(Self.expSuffix) == true }

  /// This process's app.
  public static let current = AppIdentity(bundleID: Bundle.main.bundleIdentifier)

  public static let expSuffix = ".exp"

  /// "Suslik" or "Suslik Exp": the app's name, and its folder's in Application Support and Caches.
  public var name: String { exp ? "Suslik Exp" : "Suslik" }

  /// A Keychain service of Suslik's, as this app names it (Suslik Exp's: the same plus `.exp`). On a Mac every app's
  /// generic passwords are in one keychain, so the same service would be the other app's item.
  public func keychainService(_ suslik: String) -> String { exp ? suslik + Self.expSuffix : suslik }

  /// The scheme other apps open this app's links with: `suslik`, or `suslik-exp` for Suslik Exp (one scheme per app,
  /// or macOS hands every link to whichever it picks). Inside the app every link is `suslik://` (the server writes
  /// them so); `internalLink` turns an incoming one into that.
  public var linkScheme: String { exp ? "suslik-exp" : "suslik" }

  /// The local server's VM state, in the home folder (Runtime.vmHome: its socket paths must stay short).
  public var vmHomeName: String { exp ? ".suslik-exp" : ".suslik" }

  /// ~/Library/Application Support/<name>.
  public var supportDirectory: URL {
    FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
  }

  /// ~/Library/Caches/<name>.
  public var cachesDirectory: URL {
    FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(name, isDirectory: true)
  }

  /// A fixed folder in the temporary directory (one user's, shared by every app of theirs on a Mac): Suslik's [name],
  /// Suslik Exp's [name]-exp.
  public func temporary(_ name: String) -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent(exp ? name + "-exp" : name, isDirectory: true)
  }

  /// Whether [url] is one of this app's links: `suslik://`, or this app's own scheme.
  public func isOwnLink(_ url: URL) -> Bool {
    guard let s = url.scheme?.lowercased() else { return false }
    return s == "suslik" || s == linkScheme
  }

  /// An incoming link as the app reads it: `suslik-exp://chat/1` is `suslik://chat/1`; anything else as it is.
  public func internalLink(_ url: URL) -> URL {
    guard let s = url.scheme?.lowercased(), s != "suslik", s == linkScheme,
          var c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    c.scheme = "suslik"
    return c.url ?? url
  }
}
