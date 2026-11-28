import Foundation
import Network
import Synchronization
import Testing
@testable import SuslikKit

/// The live stream ends when its connection is dead without saying so, and only then (2026-11-18: the owner's Mac sat
/// for hours on a socket the gateway no longer had: no "Thinking…", no "typing…", no live replies).
@Suite(.serialized) struct LiveHeartbeatTests {
  /// A WebSocket server on 127.0.0.1 that says hello and then nothing. [answersPings] false: it never pongs either,
  /// which is what a dropped connection looks like from the Mac (no close, no error, no frame).
  final class Server: @unchecked Sendable {
    let listener: NWListener
    let queue = DispatchQueue(label: "live-heartbeat-server")
    private let conns = Mutex<[NWConnection]>([])

    init(answersPings: Bool) throws {
      let ws = NWProtocolWebSocket.Options()
      ws.autoReplyPing = answersPings
      let params = NWParameters.tcp
      params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
      listener = try NWListener(using: params, on: .any)
      listener.newConnectionHandler = { [weak self] conn in
        guard let self else { return }
        conns.withLock { $0.append(conn) }
        conn.start(queue: queue)
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "hello", metadata: [meta])
        conn.send(content: Data(#"{"type":"hello","connected":true}"#.utf8), contentContext: ctx, isComplete: true, completion: .idempotent)
        Self.read(conn)
      }
    }

    /// Reads what comes (pings are answered, or not, by the protocol as frames are read).
    static func read(_ conn: NWConnection) {
      conn.receiveMessage { _, _, _, error in if error == nil { read(conn) } }
    }

    func start() async throws -> UInt16 {
      let ready = AsyncStream<UInt16> { cont in
        listener.stateUpdateHandler = { [listener] state in
          if case .ready = state, let port = listener.port?.rawValue { cont.yield(port); cont.finish() }
        }
      }
      listener.start(queue: queue)
      for await port in ready { return port }
      throw URLError(.cannotConnectToHost)
    }

    func stop() {
      listener.cancel()
      conns.withLock { for c in $0 { c.cancel() }; $0 = [] }
    }
  }

  /// How the stream went: whether it said hello, and when it ended (nil: still open [wait] seconds after its hello).
  struct Outcome { var hello = false; var endedAfter: Double? }

  /// The stream against a server that answers pings or not, watched for [wait] seconds or until it ends.
  /// The heartbeat's [timeout] is how late a pong may be: a test run shares the Mac with the other runner's build and
  /// tests, and a pong 0.4 s late there is load, not a dead connection (aQuietLiveConnectionStaysOpen was red so).
  func run(answersPings: Bool, timeout: Double, wait: Double) async throws -> Outcome {
    let server = try Server(answersPings: answersPings)
    let port = try await server.start()
    defer { server.stop() }
    let client = GatewayClient(server: "http://127.0.0.1:\(port)", token: "t", heartbeat: .init(every: 0.3, timeout: timeout))
    let start = Date()
    let out = Mutex(Outcome())
    let watch = Task {
      do {
        for try await ev in client.events() { if case .hello = ev { out.withLock { $0.hello = true } } }
      } catch {}
      if !Task.isCancelled { out.withLock { $0.endedAfter = Date().timeIntervalSince(start) } }
    }
    // The window starts at the hello: connecting on a busy Mac takes what it takes.
    await until("the stream's hello") { out.withLock { $0.hello || $0.endedAfter != nil } }
    let hello = Date()
    while Date().timeIntervalSince(hello) < wait, out.withLock({ $0.endedAfter == nil }) {
      try await Task.sleep(for: .milliseconds(50))
    }
    let seen = out.withLock { $0 }
    watch.cancel()
    _ = await watch.value
    return seen
  }

  @Test func aSilentDeadConnectionEndsTheStream() async throws {
    // One ping 0.3 s in, unanswered for 0.4 s: it ends (without the heartbeat it never did). On a busy Mac a little
    // later than 0.7 s, so it gets a minute (the wait ends when the stream does).
    let o = try await run(answersPings: false, timeout: 0.4, wait: 60)
    #expect(o.hello)
    #expect(o.endedAfter != nil)
  }

  @Test func aQuietLiveConnectionStaysOpen() async throws {
    // No events for 5 s, but every ping (sixteen of them) is answered: the stream stays. A pong may be 3 s late (load,
    // not a dead connection); a heartbeat that did not hear them would end it 3.3 s in, inside the window.
    let o = try await run(answersPings: true, timeout: 3, wait: 5)
    #expect(o.hello)
    #expect(o.endedAfter == nil)
  }

  @Test func checkLiveEndsADeadStreamAtOnce() async throws {
    let server = try Server(answersPings: false)
    let port = try await server.start()
    defer { server.stop() }
    // A heartbeat far off: only checkLive can end it in time.
    let client = GatewayClient(server: "http://127.0.0.1:\(port)", token: "t", heartbeat: .init(every: 60, timeout: 0.4))
    let hello = Mutex(false)
    let watch = Task { () -> Date in
      do { for try await ev in client.events() { if case .hello = ev { hello.withLock { $0 = true } } } } catch {}
      return Date()
    }
    await until("the stream's hello") { hello.withLock { $0 } }  // a check before it has nothing to end
    let checked = Date()
    await client.checkLive()
    // checkLive's own ping is unanswered for 0.4 s, and the stream ends; the heartbeat would wait 60 s.
    let timer = Task { try? await Task.sleep(for: .seconds(30)); watch.cancel() }
    let ended = await watch.value
    timer.cancel()
    #expect(ended.timeIntervalSince(checked) < 30)
  }
}
