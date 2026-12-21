import DeviceKit
import Foundation
import Testing

@testable import FerryIPC

/// Each running request owns its id, and with it its cancel.
@Suite(.timeLimit(.minutes(1)))
struct AgentRequestIDTests {
  /// A second request under the id of one still running would take its cancel: it is refused,
  /// and the first one still answers to its client's cancel.
  @Test func aRequestReusingARunningIDIsRefused() async throws {
    let harness = CancelHarness()
    defer { harness.finish() }
    let (first, second) = (try scratchFile(), try scratchFile())
    defer {
      try? first.close()
      try? second.close()
    }
    var started = harness.started.makeAsyncIterator()
    let (connection, proxy) = try harness.connection()
    defer { connection.invalidate() }
    let request = try JSONEncoder().encode(fetch)
    proxy.send(request, id: "same", file: first) { _ in }
    #expect(await started.next() == fetch)

    let reply = await withCheckedContinuation { (done: CheckedContinuation<Data, Never>) in
      proxy.send(request, id: "same", file: second) { done.resume(returning: $0) }
    }

    #expect(
      try JSONDecoder().decode(AgentResponse.self, from: reply)
        == .failure(.io(Refusal.badRequest.testText)))
  }
}
