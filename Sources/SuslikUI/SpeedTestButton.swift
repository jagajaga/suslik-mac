import SwiftUI
import SuslikKit

// feature: meetings.speedtest
/// Test Upload Speed (the Android app's Settings ▸ Meetings row): the server's speed test page in the browser, which
/// sends test data the way recordings go up and shows how fast each request went. The Mac has it at the foot of its
/// meetings, beside Upload Recording…; the iPhone at the end of its Meetings tab. While the link is asked for it says it
/// is opening; a failure comes up as an alert in plain words (`speedTestProblem`).
public struct SpeedTestButton: View {
  let test: UploadSpeedTest
  let backend: SectionsBackend

  public init(test: UploadSpeedTest, backend: SectionsBackend) {
    self.test = test
    self.backend = backend
  }

  public var body: some View {
    Button { test.start(backend) { Platform.open($0) } } label: {
      Label(test.opening ? String(localized: "Opening the Speed Test…") : String(localized: "Test Upload Speed"), systemImage: "speedometer")
    }
    .disabled(test.opening)
    .help("Open your server's upload speed test in the browser: run it where uploads are slow, and once more on Wi-Fi")
    .accessibilityIdentifier("meetings.speedtest")
  }
}

extension View {
  /// The speed test's failure, as an alert over this view.
  public func speedTestProblem(_ test: UploadSpeedTest) -> some View {
    alert("Couldn't start the speed test", isPresented: Binding(get: { test.problem != nil }, set: { if !$0 { test.problem = nil } })) {
      Button("OK") { test.problem = nil }
    } message: {
      Text(test.problem ?? "")
    }
  }
}
