import Foundation
import Testing

/// A locked Mac refuses to create a completely protected file. Check the exact protection the cache
/// requested before writing synthetic test data. Only the test target can retry a denied temporary write.
func writeProtectedFixture(_ data: Data, _ url: URL, _ options: Data.WritingOptions) throws {
  try #require(options == [.atomic, .completeFileProtection])
  let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
  try #require(url.resolvingSymlinksInPath().pathComponents.starts(with: root.pathComponents))
  do {
    try data.write(to: url, options: options)
  } catch let error as CocoaError where error.code == .fileWriteNoPermission {
    let cause = try #require(error.userInfo[NSUnderlyingErrorKey] as? NSError)
    try #require(cause.domain == NSPOSIXErrorDomain && cause.code == Int(EPERM))
    try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
  }
}
