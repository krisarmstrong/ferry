import DeviceKit
import FerryIPC
import Foundation
import Observation
import Synchronization
import Testing

@testable import FerryUI

/// The details an expanded device shows inline: when they are read, how often, and what a click
/// copies.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AppModelDetailsTests {
  let log = CallLog()
  let clock = TestClock()
  let id = DeviceID(serial: "0123456789abcdef")
  static let info = AndroidDeviceInfo(
    model: "EtherScope-nXG", androidVersion: "8.1.0", build: "OPM1", serial: "0123456789abcdef",
    battery: .init(level: 100, state: .full),
    addresses: [
      .init(interface: "wlan0", address: "192.0.2.159"),
      .init(interface: "wlan0", address: "2001:db8::159"),
    ], storage: nil)
  static let line = DevicePresentation.DetailLine(
    id: "wlan0", label: "Wi-Fi Management", address: "192.0.2.159")

  private func client(method: ConnectionMethod = .wifiADB) -> FakeClient {
    let client = FakeClient(log: log)
    client.setStatus([device(id.serial, model: "EtherScope-nXG", .ready([]), method: method)])
    client.infoReply.withLock { $0 = .deviceInfo(Self.info) }
    return client
  }

  private func model(
    _ client: FakeClient, sleep: @escaping @Sendable (Duration) async throws -> Void = { _ in }
  ) -> AppModel {
    AppModel(client: client, services: FakeServices(log: log), sleep: sleep, now: clock.now)
  }

  private var reads: Int { log.all.filter { $0 == "deviceInfo \(id.serial)" }.count }

  /// The user expanded the device after the first status, and its read has started.
  private func expanded(_ client: FakeClient) async -> AppModel {
    let model = model(client)
    await model.refresh()
    model.toggleExpansion(.device(id))
    #expect(model.isExpanded(.device(id)))
    return model
  }

  @Test func expandingADeviceReadsItsDetails() async {
    let model = model(client())
    await model.refresh()
    // Nothing is expanded, so nothing is read, until the user opens the device.
    #expect(!model.isExpanded(.device(id)))
    await model.detailsSettled()
    #expect(reads == 0)
    model.toggleExpansion(.device(id))
    #expect(model.shownDetails(of: id) == .loading)
    await model.detailsSettled()
    #expect(model.shownDetails(of: id) == .loaded(Self.info))
    #expect(reads == 1)
  }

  /// Read again at most once every 10 s, and never while a read is running.
  @Test func detailsAreReadAtMostEveryTenSeconds() async {
    let model = await expanded(client())
    model.loadExpandedDetailsIfDue()
    await model.detailsSettled()
    #expect(reads == 1)
    clock.advance(.seconds(9))
    model.loadExpandedDetailsIfDue()
    await model.detailsSettled()
    #expect(reads == 1)
    clock.advance(.seconds(1))
    model.loadExpandedDetailsIfDue()
    #expect(model.shownDetails(of: id) == .loaded(Self.info))
    await model.detailsSettled()
    #expect(reads == 2)
  }

  /// Once the helper stops answering, the devices it reported are not known: nothing is read
  /// from the one still expanded.
  @Test func nothingIsReadWhileTheHelperDoesNotAnswer() async {
    let client = client()
    let model = await expanded(client)
    await model.detailsSettled()
    #expect(reads == 1)
    client.answerStatus(with: .done)
    await model.refresh()
    #expect(model.agent == .unreachable)
    clock.advance(.seconds(10))
    model.loadExpandedDetailsIfDue()
    await model.detailsSettled()
    #expect(reads == 1)
  }

  /// While the menu is open, the device the user expanded is read at once and every 10 s
  /// after, on the menu's 2 s cadence: at 0, 10 and 20 s of 22.
  @Test func anOpenMenuRefreshesTheExpandedDevice() async {
    let holder = ModelHolder()
    let ticks = Mutex(0)
    let clock = clock
    let id = id
    let model = model(client()) { _ in
      // The user opens the device after the first status, before any time passes.
      if ticks.withLock({ $0 }) == 0 { await holder.model?.toggleExpansion(.device(id)) }
      clock.advance(.seconds(2))
      await holder.model?.detailsSettled()
      let tick = ticks.withLock { tick in
        tick += 1
        return tick
      }
      if tick > 11 { throw CancellationError() }
    }
    holder.model = model
    await model.watchWhileMenuOpen()
    #expect(log.all.filter { $0 == "status" }.count == 12)
    #expect(reads == 3)
  }

  /// Nothing is read for a device without tools, collapsed or not, nor while the menu is closed.
  @Test func nothingIsReadWithoutTheMenuOrTools() async {
    let model = await expanded(client(method: .usbFileTransfer))
    await model.detailsSettled()
    #expect(model.shownDetails(of: id) == DetailsShown.hidden)

    let closed = await expanded(client())
    await closed.detailsSettled()
    clock.advance(.seconds(30))
    for _ in 0..<3 { await closed.refresh() }
    await closed.detailsSettled()
    #expect(reads == 1)

    closed.toggleExpansion(.device(id))
    closed.loadExpandedDetailsIfDue()
    await closed.detailsSettled()
    #expect(reads == 1)
  }

  /// A failed read shows nothing at all; a later failure keeps what was read before.
  @Test func aFailureShowsNothingExtra() async {
    let client = client()
    client.infoReply.withLock { $0 = .toolFailed(.notOverADB) }
    let model = await expanded(client)
    await model.detailsSettled()
    #expect(model.shownDetails(of: id) == DetailsShown.hidden)
    #expect(model.actionError == nil)

    client.infoReply.withLock { $0 = .deviceInfo(Self.info) }
    clock.advance(.seconds(10))
    model.loadExpandedDetailsIfDue()
    // A retry after a failure is not the first read: "Loading details…" does not come back.
    #expect(model.detailReads[id] != nil)
    #expect(model.shownDetails(of: id) == DetailsShown.hidden)
    await model.detailsSettled()
    client.infoReply.withLock { $0 = .failure(.deviceDisconnected) }
    clock.advance(.seconds(10))
    model.loadExpandedDetailsIfDue()
    await model.detailsSettled()
    #expect(model.shownDetails(of: id) == .loaded(Self.info))
  }

  /// Closing the menu cancels a read still running, and the row's next read starts at once.
  @Test func closingTheMenuCancelsARunningRead() async {
    let client = HeldInfoClient(client())
    let holder = ModelHolder()
    let id = id
    let model = AppModel(
      client: client, services: FakeServices(log: log),
      sleep: { _ in
        await holder.model?.toggleExpansion(.device(id))
        await client.arrival()
        throw CancellationError()
      }, now: clock.now)
    holder.model = model
    await model.watchWhileMenuOpen()
    let read = model.detailReads[id]
    #expect(read?.task.isCancelled == true)
    // Let a read that was not cancelled finish, so the test ends either way.
    client.release()
    await model.detailsSettled()
    #expect(log.all.contains("deviceInfo \(id.serial) cancelled"))

    model.loadExpandedDetailsIfDue()
    await client.arrival()
    client.release()
    await model.detailsSettled()
    #expect(model.shownDetails(of: id) == .loaded(Self.info))
  }

  /// A read of a device that went away and came back belongs to its old session: no second read
  /// runs beside it, and its answer, arriving late, is dropped instead of overwriting newer state.
  @Test func aReadFromAnEarlierSessionIsDropped() async throws {
    let fake = client()
    let client = HeldInfoClient(fake)
    client.ignoresCancellation.store(true, ordering: .relaxed)
    let model = AppModel(
      client: client, services: FakeServices(log: log), sleep: { _ in }, now: clock.now)
    await model.refresh()
    model.toggleExpansion(.device(id))
    await client.arrival()

    let status = fake.statusReply
    fake.setStatus([])
    await model.refresh()
    fake.restoreStatus(status)
    await model.refresh()
    model.toggleExpansion(.device(id))
    #expect(model.isExpanded(.device(id)))
    // No second read started beside the held one (which would also wait forever here).
    try #require(model.shownDetails(of: id) == DetailsShown.hidden)

    let stale = AndroidDeviceInfo(
      model: "EtherScope-nXG", androidVersion: "8.0.0", build: "OLD", serial: id.serial,
      battery: nil, addresses: [], storage: nil)
    fake.infoReply.withLock { $0 = .deviceInfo(stale) }
    client.release()
    await model.detailsSettled()
    #expect(reads == 1)
    #expect(model.shownDetails(of: id) == DetailsShown.hidden)

    fake.infoReply.withLock { $0 = .deviceInfo(Self.info) }
    client.ignoresCancellation.store(false, ordering: .relaxed)
    model.loadExpandedDetailsIfDue()
    await client.arrival()
    client.release()
    await model.detailsSettled()
    #expect(reads == 2)
    #expect(model.shownDetails(of: id) == .loaded(Self.info))
  }

  /// No view reads the running reads, so starting one redraws nothing on their account.
  @Test func theRunningReadsAreNotObserved() async {
    let model = await expanded(client())
    await model.detailsSettled()
    clock.advance(.seconds(10))
    let changed = Mutex(false)
    withObservationTracking {
      _ = model.detailReads
    } onChange: {
      changed.withLock { $0 = true }
    }
    model.loadExpandedDetailsIfDue()
    #expect(model.detailReads[id] != nil)
    #expect(!changed.withLock { $0 })
    await model.detailsSettled()
  }

  /// A device that goes away takes its details with it.
  @Test func aDeviceThatGoesAwayIsForgotten() async {
    let client = client()
    let model = await expanded(client)
    await model.detailsSettled()
    client.setStatus([])
    await model.refresh()
    #expect(model.shownDetails(of: id) == DetailsShown.hidden)
  }
}

/// Lets a sleep closure reach the model it was given to.
@MainActor final class ModelHolder {
  var model: AppModel?
}

/// Sleeps that last until the test wakes them, recording what each asked for. Cancellation
/// ends a sleep (it throws) and a wait for one (it returns false), so a test's time limit can
/// always end a test whose awaited sleep never comes.
final class HeldSleeps: Sendable {
  private struct Waiter {
    let id: UUID
    let count: Int
    let continuation: CheckedContinuation<Bool, Never>
  }

  private struct Held {
    let id: UUID
    let continuation: CheckedContinuation<Void, any Error>
  }

  private struct State {
    var held: [Held] = []
    var durations: [Duration] = []
    var waiters: [Waiter] = []
  }

  private let state = Mutex(State())

  var durations: [Duration] { state.withLock { $0.durations } }

  var sleep: @Sendable (Duration) async throws -> Void {
    { duration in
      let id = UUID()
      try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
          let (ready, cancelled) = self.state.withLock { state in
            state.durations.append(duration)
            let count = state.durations.count
            let ready = state.waiters.filter { $0.count <= count }
            state.waiters.removeAll { $0.count <= count }
            guard !Task.isCancelled else { return (ready, true) }
            state.held.append(Held(id: id, continuation: continuation))
            return (ready, false)
          }
          for waiter in ready { waiter.continuation.resume(returning: true) }
          if cancelled { continuation.resume(throwing: CancellationError()) }
        }
      } onCancel: {
        let held = self.state.withLock { state in
          defer { state.held.removeAll { $0.id == id } }
          return state.held.first { $0.id == id }
        }
        held?.continuation.resume(throwing: CancellationError())
      }
    }
  }

  /// Whether `count` sleeps have been asked for; false if the waiting task was cancelled first.
  func waitForSleeper(count: Int = 1) async -> Bool {
    let id = UUID()
    return await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        let answer: Bool? = state.withLock { state in
          guard state.durations.count < count else { return true }
          guard !Task.isCancelled else { return false }
          state.waiters.append(Waiter(id: id, count: count, continuation: continuation))
          return nil
        }
        if let answer { continuation.resume(returning: answer) }
      }
    } onCancel: {
      let waiter = state.withLock { state in
        defer { state.waiters.removeAll { $0.id == id } }
        return state.waiters.first { $0.id == id }
      }
      waiter?.continuation.resume(returning: false)
    }
  }

  func wakeFirst() {
    let first = state.withLock { $0.held.isEmpty ? nil : $0.held.removeFirst() }
    first?.continuation.resume()
  }

  func wakeAll() {
    let held = state.withLock { state in
      defer { state.held = [] }
      return state.held
    }
    for sleeper in held { sleeper.continuation.resume() }
  }
}
