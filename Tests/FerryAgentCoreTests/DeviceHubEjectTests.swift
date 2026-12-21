import DeviceKit
import DeviceKitTestSupport
import Testing

@testable import FerryAgentCore

/// Ejects that meet a device the hub does not hold yet.
extension DeviceHubTests {
  /// The user ejects a device listed busy just as it is opened: the open lets it go, and it
  /// stays ejected instead of being mounted again.
  @Test func ejectWhileTheDeviceOpensKeepsItEjected() async throws {
    let device = await makeHubDevice("A")
    var harness = await HubHarness()
    defer { harness.finish() }
    await harness.transport.setBusyKeepsSerial(true)
    await harness.transport.attach(device)
    await harness.transport.setHeldByAnotherApp(device.info.id, true)
    harness.tick()
    let listed = await harness.next()
    guard case .attached(let busy) = listed, busy.state == .busy else {
      Issue.record("expected the device listed busy, got \(String(describing: listed))")
      return
    }

    await device.suspendNext(.storages)
    await harness.transport.setHeldByAnotherApp(device.info.id, false)
    let hub = harness.hub
    async let opening: Void = hub.reconcile()
    await device.waitUntilSuspended(.storages)
    await hub.eject(device.info.id)
    await device.resume(.storages)
    await opening

    #expect(await hub.devices().first { $0.id == device.info.id }?.state == .ejected)
    #expect(await harness.transport.isParked(device.info.id))
    await #expect(throws: TransportError.deviceNotFound(device.info.id)) {
      _ = try await hub.session(for: device.info.id)
    }
  }
}
