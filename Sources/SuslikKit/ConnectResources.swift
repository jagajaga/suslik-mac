// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

// feature: connect.list
/// The files this app ships for Connections (Resources/connect: the server's generated extension catalogue and its
/// kinds, copied by scripts/sync-catalog.sh). Read from wherever the build put them, never through `Bundle.module`
/// (whose accessor keeps the builder's path in the binary and stops the app when the bundle is missing):
/// - the Mac app: Contents/Resources/connect (scripts/bundle.sh copies them there);
/// - the iPhone app, `swift run` and `swift test`: the package's resource bundle beside the app, the executable or the
///   test bundle, flat or with Contents/Resources.
/// nil when it is nowhere: the callers then do without (an older server's fields, no first paint).
enum ConnectResources {
  static let bundleName = "Suslik_SuslikKit.bundle"
  private final class Marker {}

  /// Where `connect/` may be, in order.
  static var directories: [URL] {
    let main = Bundle.main, own = Bundle(for: Marker.self)
    var out: [URL] = []
    if let r = main.resourceURL { out.append(r.appendingPathComponent("connect")) }
    let bases = [main.resourceURL, main.bundleURL, own.resourceURL, own.bundleURL, own.bundleURL.deletingLastPathComponent()].compactMap { $0 }
    for base in bases {
      let b = base.appendingPathComponent(bundleName)
      out.append(b.appendingPathComponent("connect"))
      out.append(b.appendingPathComponent("Contents/Resources/connect"))
    }
    return out
  }

  /// connect/[name] as shipped; nil when it is not there.
  static func data(_ name: String) -> Data? {
    for dir in directories {
      if let d = try? Data(contentsOf: dir.appendingPathComponent(name)) { return d }
    }
    return nil
  }
}
