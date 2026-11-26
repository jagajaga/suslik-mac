import Foundation
import Testing
@testable import SuslikKit

/// Every request has a time limit in all (the contract: a read on screen 15 s, 10 s to connect; a change 30 s; files,
/// uploads and read-aloud their own), and one that runs out says so in the contract's words: never an endless spinner.
extension OfflineNetworkTests {
  @Suite struct TimeoutTests {
    @Test func aReadThatGetsNoAnswerGivesUpAtItsLimitWithTheContractsWords() async throws {
      NetStub.reset(.hang)
      let gw = NetStub.client()
      let t0 = Date()
      do { _ = try await gw.inbox(); Issue.record("a hanging read must not succeed") } catch let e as GatewayError {
        #expect(e.timedOut)
        #expect(e.isNetwork, "the outbox and the offline queue treat it as no answer")
        #expect(e.message == "The server didn't answer in 1 s.")
      }
      let took = Date().timeIntervalSince(t0)
      #expect(took >= 0.9 && took < 3, "took \(took) s")
      // Seconds without a byte: a read's connect limit.
      #expect(NetStub.requests.last?.timeoutInterval == 1)
    }

    @Test(.timeLimit(.minutes(1))) func anAnswerThatNeverEndsGivesUpAtTheLimitInAll() async throws {
      // Bytes keep coming, so the seconds-without-a-byte limit never fires: only the limit in all ends it.
      NetStub.reset(.trickle)
      let gw = NetStub.client(timeouts: .init(read: 1, connect: 1, mutation: 1, transfer: 2))
      let t0 = Date()
      do { _ = try await gw.inbox(); Issue.record("a never-ending answer must not succeed") } catch let e as GatewayError {
        #expect(e.timedOut)
        #expect(e.message == "The server didn't answer in 1 s.")
      }
      #expect(Date().timeIntervalSince(t0) < 3)
    }

    @Test func aChangeThatGetsNoAnswerGivesUpAtTheMutationLimit() async throws {
      NetStub.reset(.hang)
      let gw = NetStub.client(timeouts: .init(read: 5, connect: 4, mutation: 1, transfer: 5))
      let t0 = Date()
      do { try await gw.inboxRead("n1"); Issue.record("a hanging change must not succeed") } catch let e as GatewayError {
        #expect(e.timedOut)
        #expect(e.message == "The server didn't answer in 1 s.")
      }
      #expect(Date().timeIntervalSince(t0) < 3)
      #expect(NetStub.requests.last?.timeoutInterval == 1)
    }

    @Test(.timeLimit(.minutes(1))) func aReadUsesTheReadLimitNotTheMutationOne() async throws {
      // A stalled answer (bytes keep coming): only the limit in all ends it, and for a read that is the read's.
      NetStub.reset(.trickle)
      let gw = NetStub.client(timeouts: .init(read: 1, connect: 1, mutation: 20, transfer: 20))
      let t0 = Date()
      await #expect(throws: GatewayError.self) { _ = try await gw.chats() }
      #expect(Date().timeIntervalSince(t0) < 3)
    }

    @Test func aDownloadHasItsOwnLongerLimit() async throws {
      NetStub.reset(.hang)
      let gw = NetStub.client(timeouts: .init(read: 0.3, connect: 0.3, mutation: 1.5, transfer: 1.2))
      let t0 = Date()
      do { _ = try await gw.fileData(fileId: "f1"); Issue.record("must time out") } catch let e as GatewayError {
        #expect(e.timedOut)
      }
      #expect(Date().timeIntervalSince(t0) >= 1.1, "a file is given the transfer limit, not a page's")
    }

    @Test func aRefusedConnectionIsNoAnswerAtOnceNotATimeout() async throws {
      NetStub.reset(.offline)
      let t0 = Date()
      do { _ = try await NetStub.client().inbox(); Issue.record("must fail") } catch let e as GatewayError {
        #expect(e.isNetwork)
        #expect(!e.timedOut)
      }
      #expect(Date().timeIntervalSince(t0) < 0.5)
    }

    @Test func anAnswerInTimeIsJustTheAnswer() async throws {
      NetStub.reset(.serve { _ in (200, Data(#"{"items":[]}"#.utf8), [:]) })
      #expect(try await NetStub.client().inbox().isEmpty)
    }

    @Test func theStandardLimitsAreTheContracts() {
      let t = GatewayClient.Timeouts.standard
      #expect(t.read == 15 && t.connect == 10 && t.mutation == 30)
      #expect(GatewayError.timedOut(after: 15).message == "The server didn't answer in 15 s.")
      #expect(GatewayClient(server: "https://gw.example.test", token: nil).timeouts.read == 15)
    }
  }
}
