import AppKit
import Darwin

/// A first launch from outside Applications (Downloads, the disk image, a translocated copy) offers, once, to move Suslik
/// into Applications and start it from there, as LetsMove does: "Move to Applications" or "Not Now". A copy already in
/// Applications is quit and put in the Trash first. /Applications when this user may write to it (no administrator
/// prompt), else ~/Applications; if that fails, an alert says how to finish in Finder and this copy keeps running.
/// (macOS's App Management protection can refuse to let one copy replace another; Finder may.) Never for the demo,
/// the screenshot and bench runs, tests, or a binary outside Suslik.app.
enum MoveToApplications {
  static let askedKey = "MoveToApplicationsAsked"

  /// Where the app is installed (the first that exists and is writable is the destination).
  static var applicationsFolders: [URL] {
    [URL(fileURLWithPath: "/Applications"), FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
  }

  /// True when `bundle` is inside one of `folders` (at any depth: /Applications/Utilities/Suslik.app counts).
  static func isInstalled(_ bundle: URL, in folders: [URL]) -> Bool {
    let path = bundle.resolvingSymlinksInPath().standardizedFileURL.path
    return folders.contains { f in
      let dir = f.resolvingSymlinksInPath().standardizedFileURL.path
      return path.hasPrefix(dir.hasSuffix("/") ? dir : dir + "/")
    }
  }

  /// Whether to ask: a real Suslik.app, not installed yet, not asked before, and not a run no one is at.
  static func shouldOffer(bundle: URL, folders: [URL], asked: Bool, automated: Bool) -> Bool {
    bundle.pathExtension == "app" && !automated && !asked && !isInstalled(bundle, in: folders)
  }

  /// The copy the user opened: macOS runs a quarantined app opened from where it was downloaded from a read-only,
  /// randomly named mount (App Translocation); this is the original's path then.
  static func originalURL(of bundle: URL) -> URL {
    guard bundle.path.contains("/AppTranslocation/"),
          let lib = dlopen("/System/Library/Frameworks/Security.framework/Security", RTLD_LAZY) else { return bundle }
    defer { dlclose(lib) }
    typealias Fn = @convention(c) (CFURL, UnsafeMutablePointer<Unmanaged<CFError>?>?) -> Unmanaged<CFURL>?
    guard let sym = dlsym(lib, "SecTranslocateCreateOriginalPathForURL") else { return bundle }
    let f = unsafeBitCast(sym, to: Fn.self)
    return f(bundle as CFURL, nil)?.takeRetainedValue() as URL? ?? bundle
  }

  /// The mount point when `url` is on a read-only volume (an opened disk image), else nil.
  static func readOnlyVolume(of url: URL) -> URL? {
    let v = try? url.resourceValues(forKeys: [.volumeIsReadOnlyKey, .volumeURLKey])
    return v?.volumeIsReadOnly == true ? v?.volume : nil
  }

  /// Puts `source` (an app bundle) into `folder` under the same name, replacing a copy there (moved to the Trash, so
  /// nothing is lost), and returns the new path. The source goes to the Trash too, unless it is on a disk image. The
  /// copy loses the download quarantine: the user opened it already.
  @discardableResult
  static func install(_ source: URL, into folder: URL, fm: FileManager = .default) throws -> URL {
    let dest = folder.appendingPathComponent(source.lastPathComponent)
    if !fm.fileExists(atPath: folder.path) { try fm.createDirectory(at: folder, withIntermediateDirectories: true) }
    if fm.fileExists(atPath: dest.path) {
      do { try fm.trashItem(at: dest, resultingItemURL: nil) } catch { try fm.removeItem(at: dest) }
    }
    // Copied, as LetsMove does (a move of the running app across /Users' firmlink to /Applications left the source
    // behind on macOS 26); then the source goes to the Trash, unless it is on the read-only disk image.
    try fm.copyItem(at: source, to: dest)
    if readOnlyVolume(of: source) == nil {
      do { try fm.trashItem(at: source, resultingItemURL: nil) } catch {
        NSLog("MoveToApplications: the copy left behind stays (%@)", String(describing: error))
      }
    }
    removeQuarantine(dest)
    return dest
  }

  /// The destination folder: /Applications when this user may write there, else ~/Applications.
  static func destination(fm: FileManager = .default) -> URL {
    let system = applicationsFolders[0]
    return fm.isWritableFile(atPath: system.path) ? system : applicationsFolders[1]
  }

  private static func removeQuarantine(_ url: URL) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
    p.arguments = ["-d", "-r", "com.apple.quarantine", url.path]
    p.standardError = FileHandle.nullDevice
    try? p.run()
    p.waitUntilExit()
  }

  /// Asks the copies of Suslik running from `dest` to quit, then waits a little for them.
  @MainActor private static func quitCopies(at dest: URL) {
    let me = ProcessInfo.processInfo.processIdentifier
    let path = dest.resolvingSymlinksInPath().standardizedFileURL.path
    let others = NSWorkspace.shared.runningApplications.filter {
      $0.processIdentifier != me && $0.bundleURL?.resolvingSymlinksInPath().standardizedFileURL.path == path
    }
    others.forEach { $0.terminate() }
    let deadline = Date().addingTimeInterval(10)
    while others.contains(where: { !$0.isTerminated }) && Date() < deadline {
      RunLoop.current.run(until: Date().addingTimeInterval(0.1))
    }
    others.filter { !$0.isTerminated }.forEach { $0.forceTerminate() }
  }

  /// Offers the move when it should. True when Suslik is relaunching from Applications (the caller stops starting up).
  @MainActor static func offerIfNeeded() -> Bool {
    let o = LaunchOptions.current
    let automated = o.demo || o.screenshotDir != nil || o.benchScroll || o.stress != nil
      || NSClassFromString("XCTestCase") != nil || ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    let bundle = Bundle.main.bundleURL, source = originalURL(of: bundle)
    let defaults = UserDefaults.standard
    guard shouldOffer(bundle: source, folders: applicationsFolders, asked: defaults.bool(forKey: askedKey), automated: automated)
    else { return false }
    NSLog("MoveToApplications: offering to move %@", source.path)
    defaults.set(true, forKey: askedKey)

    let alert = NSAlert()
    alert.messageText = "Move Suslik to Applications?"
    alert.informativeText = "Suslik is running from \(placeName(of: source)). In your Applications folder it is easy to find and keeps itself up to date."
    alert.addButton(withTitle: "Move to Applications")
    alert.addButton(withTitle: "Not Now")
    NSApp.activate()
    // A run that checks this flow answers with -MoveToApplicationsAnswer move|later (nobody is at that screen).
    let answer = defaults.string(forKey: "MoveToApplicationsAnswer")
    let move = answer.map { $0 == "move" } ?? (alert.runModal() == .alertFirstButtonReturn)
    guard move else { NSLog("MoveToApplications: not now"); return false }

    let folder = destination()
    do {
      quitCopies(at: folder.appendingPathComponent(source.lastPathComponent))
      let dest = try install(source, into: folder)
      NSLog("MoveToApplications: moved to %@, relaunching", dest.path)
      relaunch(dest, detaching: readOnlyVolume(of: source))
      NSApp.terminate(nil)
      return true
    } catch {
      NSLog("MoveToApplications: could not move to %@: %@", folder.path, String(describing: error))
      let failed = NSAlert()
      failed.alertStyle = .warning
      failed.messageText = "Suslik could not be moved to Applications"
      failed.informativeText = "macOS did not allow it (\(error.localizedDescription)). Drag Suslik onto the Applications folder in Finder instead."
      failed.addButton(withTitle: "Show in Finder")
      failed.addButton(withTitle: "OK")
      if answer == nil, failed.runModal() == .alertFirstButtonReturn {
        NSWorkspace.shared.activateFileViewerSelecting([source])
      }
      return false
    }
  }

  private static func placeName(of url: URL) -> String {
    if readOnlyVolume(of: url) != nil { return "the disk image" }
    let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first
    if let d = downloads, isInstalled(url, in: [d]) { return "your Downloads folder" }
    return "“\(url.deletingLastPathComponent().lastPathComponent)”"
  }

  /// Starts `app` once this process has ended, then ejects the disk image it came from (if any).
  private static func relaunch(_ app: URL, detaching volume: URL?) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/bin/sh")
    p.arguments = ["-c", """
      while kill -0 "$1" 2>/dev/null; do sleep 0.2; done
      /usr/bin/open "$2"
      [ -n "$3" ] && /usr/bin/hdiutil detach "$3" -quiet
      exit 0
      """, "sh", String(ProcessInfo.processInfo.processIdentifier), app.path, volume?.path ?? ""]
    try? p.run()
  }
}
