import AppKit
import SwiftUI
import SuslikKit

/// `Suslik --demo --bench-scroll [--bench-out FILE] [--size WxH]`: opens the demo's 500-message chat (long text,
/// tables, code, pictures, replies), loads all of it, then scrolls it programmatically — to the top slowly, back down
/// fast, and once more as a fling — and logs every frame's interval from the display link: the hitches (frames later
/// than one and a half refresh periods), the hitch time per second of scrolling (Apple's measure), and what row
/// set-up cost on the main thread. Needs a screen session (a display link does not tick without one).
@MainActor
enum ScrollBench {
  static let messages = 500
  static var window: NSWindow?
  private static var runner: Runner?

  static func run() {
    let model = AppModel()
    guard let store = model.store else { return }
    let size = LaunchOptions.current.size ?? CGSize(width: 1180, height: 820)
    let w = NSWindow(contentRect: NSRect(origin: CGPoint(x: 80, y: 80), size: size),
                     styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
    w.title = "Suslik — scroll benchmark"
    w.contentView = NSHostingView(rootView: RootView(store: store, signOut: {}))
    for other in NSApp.windows where other !== w { other.close() }
    NSApp.activate(ignoringOtherApps: true)
    w.makeKeyAndOrderFront(nil)
    window = w
    let out = LaunchOptions.current.benchOut ?? FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("Logs/Suslik/scroll-bench.txt").path
    Task {
      try? await Task.sleep(nanoseconds: 1_500_000_000)
      let opened = CACurrentMediaTime()
      NotificationCenter.default.post(name: .suslikShow, object: "chat:\(DemoBackend.benchChatId)")
      // Every page of the chat, as scrolling to its top would load them.
      _ = await store.loadUntil(DemoBackend.benchChatId, messageId: 1)
      var waited = 0
      while (ChatListController.current?.rowCount ?? 0) < messages, waited < 400 {
        try? await Task.sleep(nanoseconds: 25_000_000)
        waited += 1
      }
      let loaded = CACurrentMediaTime() - opened
      print("bench: \(ChatListController.current?.rowCount ?? 0) rows in the list after \(Int(loaded * 1000)) ms")
      try? await Task.sleep(nanoseconds: 800_000_000)
      guard let list = ChatListController.current else { write("no chat list on screen", to: out); NSApp.terminate(nil); return }
      let r = Runner(list: list, view: w.contentView!, loaded: loaded, rows: list.rowCount, out: out)
      runner = r
      r.start()
    }
  }

  static func write(_ text: String, to path: String) {
    try? FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
    try? Data(text.utf8).write(to: URL(fileURLWithPath: path))
    print(text)
  }

  /// Drives the scroll from the display link and records each frame's interval.
  @MainActor final class Runner: NSObject {
    let list: ChatListController
    let view: NSView
    let loaded: CFTimeInterval
    let rows: Int
    let out: String
    private var link: CADisplayLink?
    /// The passes: points per second (negative: up, towards older messages).
    private var passes: [(name: String, speed: CGFloat)] = [("up, 1500 pt/s", -1500), ("down, 4000 pt/s", 4000), ("up, fling 8000 pt/s", -8000)]
    private var pass = 0
    private var last: CFTimeInterval = 0
    private var y: CGFloat = 0
    private var intervals: [[Double]] = [[], [], []]
    private var period: Double = 1.0 / 60
    private var setupStart = (time: 0.0, count: 0)
    private var started: CFTimeInterval = 0

    init(list: ChatListController, view: NSView, loaded: CFTimeInterval, rows: Int, out: String) {
      self.list = list; self.view = view; self.loaded = loaded; self.rows = rows; self.out = out
    }

    func start() {
      list.benchScroll(to: list.benchRange.upperBound)
      y = list.benchRange.upperBound
      setupStart = (MessageRowView.setupTime, MessageRowView.setups)
      started = CACurrentMediaTime()
      let l = view.displayLink(target: self, selector: #selector(tick(_:)))
      l.add(to: .main, forMode: .common)
      link = l
      // Without a screen session the display link never ticks: say so instead of waiting for ever.
      DispatchQueue.main.asyncAfter(deadline: .now() + 10) { [weak self] in
        MainActor.assumeIsolated {
          guard let self, self.intervals.allSatisfy(\.isEmpty) else { return }
          ScrollBench.write("Suslik scroll benchmark: the display link did not tick in 10 s (no screen session?); rows \(self.rows), loaded in \(self.ms(self.loaded)) ms\n", to: self.out)
          NSApp.terminate(nil)
        }
      }
    }

    @objc private func tick(_ l: CADisplayLink) {
      let now = l.timestamp
      if l.duration > 0 { period = l.duration }
      defer { last = now }
      guard last > 0 else { return }
      let dt = now - last
      intervals[pass].append(dt)
      let range = list.benchRange
      y += passes[pass].speed * CGFloat(dt)
      let done = passes[pass].speed < 0 ? y <= range.lowerBound : y >= range.upperBound
      y = min(max(range.lowerBound, y), range.upperBound)
      list.benchScroll(to: y)
      if done {
        pass += 1
        if pass == passes.count { finish(); return }
      }
    }

    private func finish() {
      link?.invalidate()
      link = nil
      let total = CACurrentMediaTime() - started
      var report = "Suslik scroll benchmark, \(Date().formatted(.iso8601))\n"
      report += "rows: \(rows), loaded in \(ms(loaded)) ms (open to every row in the list, layouts made off the main thread)\n"
      report += "display refresh: \(String(format: "%.1f", 1 / period)) Hz (period \(ms(period)) ms); window \(Int(view.bounds.width))×\(Int(view.bounds.height))\n"
      for (i, p) in passes.enumerated() { report += summary(p.name, intervals[i]) }
      report += summary("all", intervals.flatMap { $0 })
      let setups = MessageRowView.setups - setupStart.count
      let setupTime = MessageRowView.setupTime - setupStart.time
      report += "row set-ups while scrolling: \(setups), main-thread time \(ms(setupTime)) ms (\(setups > 0 ? String(format: "%.3f", setupTime * 1000 / Double(setups)) : "–") ms per row)\n"
      report += "text laid out on the main thread (no ready layout): \(ChatListController.syncLayouts); SwiftUI part measures: \(PartsMeasure.shared.measured)\n"
      report += "total \(String(format: "%.1f", total)) s\n"
      ScrollBench.write(report, to: out)
      NSApp.terminate(nil)
    }

    private func summary(_ name: String, _ v: [Double]) -> String {
      guard !v.isEmpty else { return "\(name): no frames\n" }
      let s = v.sorted()
      func q(_ p: Double) -> Double { s[min(s.count - 1, Int(Double(s.count - 1) * p))] }
      let late = v.filter { $0 > period * 1.5 }
      let hitch = late.reduce(0) { $0 + ($1 - period) }
      let seconds = v.reduce(0, +)
      return "\(name): \(v.count) frames in \(String(format: "%.2f", seconds)) s, \(String(format: "%.1f", Double(v.count) / seconds)) fps; "
        + "interval p50 \(ms(q(0.5))) p95 \(ms(q(0.95))) p99 \(ms(q(0.99))) max \(ms(s.last!)) ms; "
        + "hitches (>1.5 frames) \(late.count), > 16.7 ms \(v.filter { $0 > 0.0167 }.count), > 33 ms \(v.filter { $0 > 0.033 }.count); "
        + "hitch time \(String(format: "%.1f", hitch * 1000 / max(seconds, 0.001))) ms/s\n"
    }

    private func ms(_ t: Double) -> String { String(format: "%.1f", t * 1000) }
  }
}
