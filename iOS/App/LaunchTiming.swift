import Foundation

/// Time to first content: from the process's start (the kernel's own start time, before dyld) to the first frame with
/// the chat list's rows, written once to Documents/first-content-ms (the captures read it with simctl).
enum LaunchTiming {
  private static var done = false
  private static var marks: [(String, Int)] = []

  /// A step on the way (written with the total, for the captures' log): "app", "store", "root"…
  static func mark(_ what: String) {
    guard !done else { return }
    marks.append((what, Int(Date().timeIntervalSince(processStart) * 1000)))
  }

  static var processStart: Date {
    var info = kinfo_proc()
    var size = MemoryLayout<kinfo_proc>.stride
    var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
    guard sysctl(&mib, 4, &info, &size, nil, 0) == 0 else { return Date() }
    let t = info.kp_proc.p_starttime
    return Date(timeIntervalSince1970: Double(t.tv_sec) + Double(t.tv_usec) / 1_000_000)
  }

  static func firstContent() {
    guard !done else { return }
    done = true
    let ms = Int(Date().timeIntervalSince(processStart) * 1000)
    let steps = marks.map { "\($0.0) \($0.1)" }.joined(separator: ", ")
    print("first-content-ms \(ms) (\(steps))")
    if let dir = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first {
      try? Data("\(ms) (\(steps))\n".utf8).write(to: dir.appendingPathComponent("first-content-ms"))
    }
  }
}
