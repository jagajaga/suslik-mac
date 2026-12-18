import Foundation

/// How the files that must stay shut while the device is locked are written (his circles state, the connections
/// overview, the Google set-up): complete file protection. Every such write takes its protection from here, and no
/// other source file names complete protection or none (KeptFileTests).
enum KeptFile {
  /// `.completeFileProtection`. Only a debug build's tests on a host whose screen session is locked write without it:
  /// a locked Mac refuses completely protected writes (EPERM) whoever asks, and the builder's screen session is locked
  /// with nobody there to unlock it. The test scripts say so with SUSLIK_TEST_HOST_LOCKED=1. A release build has no
  /// other answer: the branch is compiled out.
  static var protection: Data.WritingOptions {
    protection(ProcessInfo.processInfo.environment, underTests: NSClassFromString("XCTestCase") != nil)
  }

  /// Without the opt-in, or outside tests (no XCTest loaded: not `swift test`, not an Xcode test run), complete.
  static func protection(_ env: [String: String], underTests: Bool) -> Data.WritingOptions {
    #if DEBUG
    if underTests && env["SUSLIK_TEST_HOST_LOCKED"] == "1" { return .noFileProtection }
    #endif
    return .completeFileProtection
  }
}
