import Foundation
import Observation

/// Sends the finished call recordings to Meeting Sync as Upload Recording… sends a file (RecordingUpload.send: the
/// same transcript and summary as every recording), each to the server it was recorded under, and deletes a
/// recording on this Mac only once the server holds all of it. A failed upload is tried again after 15 s, then twice
/// as long each time up to 15 min; `kick` tries at once (launch, sign-in, the network coming back). A recording left
/// when the app quits is sent on the next launch.
@MainActor @Observable
public final class RecordingQueue {
  public enum Status: Equatable, Sendable {
    case uploading
    /// The last try failed (why, in plain words); the next one is at `retry`.
    case waiting(reason: String, retry: Date)
  }

  public private(set) var status: [UUID: Status] = [:]
  /// Called when the server holds a recording (the Meetings list reloads to show it processing).
  public var onUploaded: (@MainActor (CallRecordingMeta) -> Void)?

  public typealias Send = @Sendable (URL, CallRecordingMeta) async throws -> Void
  private let shelf: RecordingShelf
  private let send: Send
  private let server: @MainActor () -> String?
  /// The time now (tests set it).
  private let clock: @MainActor () -> Date
  private var failures: [UUID: Int] = [:]
  private var notBefore: [UUID: Date] = [:]
  private var loop: Task<Void, Never>?
  /// A pass is under way, or about to start (set by `kick` itself, before its task runs).
  private(set) var busy = false
  private var again = false

  public init(shelf: RecordingShelf, server: @escaping @MainActor () -> String?, clock: @escaping @MainActor () -> Date = { Date() },
              send: @escaping Send) {
    self.shelf = shelf
    self.server = server
    self.clock = clock
    self.send = send
  }

  /// Seconds before try `n + 1` after `n` failures in a row: 15, 30, 60… up to 900.
  public static func backoff(_ failures: Int) -> Double { min(900, 15 * pow(2, Double(max(0, failures - 1)))) }

  /// Every ready recording of the signed-in server that is due, one after the other. Returns when the next one is due
  /// (nil: nothing waits).
  @discardableResult
  public func runOnce(now: Date = Date()) async -> Date? {
    guard let current = server() else { return nil }
    for m in shelf.all() where m.state == .ready && m.server == current {
      if let t = notBefore[m.id], t > now { continue }
      // Already on its way (a kick while a pass sends it).
      if status[m.id] == .uploading { continue }
      // Signed out, or into another account, while the one before was sent.
      guard server() == m.server else { break }
      guard let file = shelf.file(m) else { continue }
      status[m.id] = .uploading
      do {
        try await send(file, m)
        shelf.uploaded(m)
        status[m.id] = nil; failures[m.id] = nil; notBefore[m.id] = nil
        onUploaded?(m)
      } catch is CancellationError {
        status[m.id] = nil
        return nil
      } catch let f as UploadFailure where f.refused {
        // Refused for good: trying every 15 minutes for ever would not change it.
        shelf.refused(m, reason: f.message)
        status[m.id] = nil; failures[m.id] = nil; notBefore[m.id] = nil
      } catch {
        let n = (failures[m.id] ?? 0) + 1
        failures[m.id] = n
        // From when it failed: a long upload that failed is not tried again at once.
        let at = max(now, clock()).addingTimeInterval(Self.backoff(n))
        notBefore[m.id] = at
        status[m.id] = .waiting(reason: (error as? UploadFailure)?.message ?? PlainReason.of(error), retry: at)
      }
    }
    let waiting = shelf.all().filter { $0.state == .ready && $0.server == current }.compactMap { notBefore[$0.id] }
    return waiting.min()
  }

  /// Try now: every waiting recording is due at once. A pass under way goes round once more; a loop waiting for the
  /// next retry is replaced. `busy` is set here, before the task starts, so two kicks in a row make one pass, and a
  /// pass is never cancelled mid-upload (its recording would be left marked as on its way).
  public func kick() {
    notBefore = [:]
    if busy { again = true; return }
    busy = true
    loop?.cancel()
    loop = Task { [weak self] in await self?.run() }
  }

  private func run() async {
    guard !Task.isCancelled else { busy = false; return }
    busy = true
    var next: Date?
    repeat {
      again = false
      next = await runOnce()
    } while again
    busy = false
    guard let next else { return }
    try? await Task.sleep(for: .seconds(max(1, next.timeIntervalSinceNow)))
    guard !Task.isCancelled else { return }
    await run()
  }
}
