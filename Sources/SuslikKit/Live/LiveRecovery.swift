import Foundation

// feature: live.session
/// Calls this Mac still has to hand over: their journals (LiveJournal) outlived the run that made them (the app quit or
/// crashed mid-call, or Stop came while the gateway was away and the app was closed before it came back, or the
/// gateway's save failed). Each is resumed on its session, given what the gateway lacks and ended, one client each,
/// for as long as it takes; its journal goes once the gateway says saved or discarded.
public actor LiveRecovery {
  public static let shared = LiveRecovery()
  private var running: [String: Task<Void, Never>] = [:]

  public init() {}

  /// Starts finishing every pending journal in `dir` that no client of this run is using. `mayStartSession`: whether a
  /// recovered call may open a new session now (never while another call is live: a start ends the owner's open session).
  public func run(dir: URL = LiveJournal.directory, transport: LiveTransport, mayStartSession: @escaping @Sendable () async -> Bool) {
    for url in LiveJournal.pending(in: dir) where running[url.path] == nil && !LiveJournal.isInUse(url) {
      guard let j = try? LiveJournal.open(url) else { continue }
      let client = LiveClient(transport: transport, restoring: j)
      let path = url.path
      running[path] = Task {
        await client.allowNewSession(mayStartSession)
        _ = try? await client.recover()
        await client.close()
        await self.finished(path)
      }
    }
  }

  private func finished(_ path: String) { running[path] = nil }

  /// Calls being finished now.
  public var pending: Int { running.count }

  /// Waits (up to `timeout` s) for the calls being finished: a new call's start would end one still open on the gateway.
  public func settle(timeout: Double) async {
    let until = Date().addingTimeInterval(timeout)
    while !running.isEmpty, Date() < until { try? await Task.sleep(for: .milliseconds(200)) }
  }
}
