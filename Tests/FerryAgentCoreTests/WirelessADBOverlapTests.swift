import ADBTransport
import DeviceKit
import Foundation
import Testing

@testable import FerryAgentCore

/// The reconnect pass runs outside the gate, so a user's reconnect to the same remembered address
/// can overlap it: a connect that fails then must not disconnect what the other is connecting.
@Suite(.timeLimit(.minutes(1)))
struct WirelessADBOverlapTests {
  static let address = "192.0.2.31:5555"

  /// The pass's connect fails while the user's is still under way: the pass leaves the address
  /// alone, and the user's connect keeps the device it reaches.
  @Test func aFailedConnectLeavesAnOverlappingOneConnected() async throws {
    let adb = FakeWirelessADB()
    let file = WirelessADBTests.storeFile()
    defer { try? FileManager.default.removeItem(at: file) }
    await WirelessADBRememberedTests.rememberEtherScope(adb, file)
    let unit = try #require(await adb.units[Self.address])
    await adb.holdConnects(to: [Self.address])
    let wireless = WirelessADB(adb: adb, store: file, timing: WirelessADBTests.fast)
    let running = Task { await wireless.run() }
    defer { running.cancel() }
    await adb.publish()
    #expect(try await eventually { await adb.inFlight == 1 })
    let user = Task { await wireless.reconnect(WirelessADBTests.etherScope.id) }
    #expect(try await eventually { await adb.inFlight == 2 })

    // The pass's connect finds nothing there.
    await adb.set { $0.units[Self.address] = nil }
    await adb.resumeOldestHeldConnect()
    #expect(try await eventually { await wireless.reconnecting == nil })
    #expect(await !adb.calls.contains(.disconnect(Self.address)))

    await adb.set { $0.units[Self.address] = unit }
    await adb.resumeOldestHeldConnect()
    #expect(await user.value == .connected)
    #expect(await !adb.calls.contains(.disconnect(Self.address)))
    #expect(await adb.listed[Self.address] == .device)
  }

  /// The other order: the user's connect succeeds first, then the pass's, begun earlier, fails.
  /// The device the user just connected stays connected.
  @Test func aConnectThatFailsAfterALaterOneSucceededLeavesItConnected() async throws {
    let adb = FakeWirelessADB()
    let file = WirelessADBTests.storeFile()
    defer { try? FileManager.default.removeItem(at: file) }
    await WirelessADBRememberedTests.rememberEtherScope(adb, file)
    let unit = try #require(await adb.units[Self.address])
    await adb.holdConnects(to: [Self.address])
    let wireless = WirelessADB(adb: adb, store: file, timing: WirelessADBTests.fast)
    let running = Task { await wireless.run() }
    defer { running.cancel() }
    await adb.publish()
    #expect(try await eventually { await adb.inFlight == 1 })
    let user = Task { await wireless.reconnect(WirelessADBTests.etherScope.id) }
    #expect(try await eventually { await adb.inFlight == 2 })

    await adb.resumeNewestHeldConnect()
    #expect(await user.value == .connected)

    // The pass's connect, still waiting, then finds nothing there.
    await adb.set { $0.units[Self.address] = nil }
    await adb.resumeOldestHeldConnect()
    #expect(try await eventually { await wireless.reconnecting == nil })
    #expect(await !adb.calls.contains(.disconnect(Self.address)))
    await adb.set { $0.units[Self.address] = unit }
  }
}
