import Foundation

// feature: updates
/// When a downloaded update may install itself and relaunch the app without waiting for Quit (Sources/Suslik/Updates.swift):
/// Suslik stays open for days (its menu bar extra, the local tools), so "on quit" alone kept installs on an old build
/// for good. It waits until the Mac has been left alone a while, and never cuts off a live session.
public enum UpdateInstallTime {
  /// No keyboard, mouse or trackpad input for this long.
  public static let idleSeconds: TimeInterval = 10 * 60
  /// How often a waiting update looks again.
  public static let recheckSeconds: TimeInterval = 60

  public static func now(secondsSinceInput: TimeInterval, busy: Bool) -> Bool {
    !busy && secondsSinceInput >= idleSeconds
  }
}
