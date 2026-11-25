import Foundation
@testable import SuslikKit

/// A CommandRunner that records what it was asked and answers from a script. Never runs anything.
final class FakeRunner: CommandRunner, @unchecked Sendable {
  struct Call: Sendable { var argv: [String]; var stdin: Data?; var env: [String: String] }
  private let lock = NSLock()
  private var _calls: [Call] = []
  private let reply: @Sendable ([String]) -> CommandResult
  init(reply: @escaping @Sendable ([String]) -> CommandResult = { _ in CommandResult(status: 0, tail: []) }) { self.reply = reply }
  /// A script that also sees stdin, to tell apart several `colima ssh` calls that share one argv.
  init(scripted: @escaping @Sendable (_ argv: [String], _ stdin: Data?) -> CommandResult) { self.reply = { _ in CommandResult(status: 0, tail: []) }; self.scripted = scripted }
  private var scripted: (@Sendable ([String], Data?) -> CommandResult)?
  var calls: [Call] { lock.withLock { _calls } }

  func run(_ argv: [String], stdin: Data?, env: [String: String],
           onLine: @escaping @Sendable (String) -> Void) async throws -> CommandResult {
    lock.withLock { _calls.append(Call(argv: argv, stdin: stdin, env: env)) }
    let r = scripted?(argv, stdin) ?? reply(argv)
    r.tail.forEach(onLine)
    return r
  }
}
