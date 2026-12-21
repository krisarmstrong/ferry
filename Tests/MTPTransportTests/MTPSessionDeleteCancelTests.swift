import DeviceKit
import DeviceKitTestSupport
import Foundation
import Testing

@testable import MTPTransport

/// A folder's delete is one device call per object, so a request its client gave up on stops
/// between them rather than emptying the whole folder.
struct MTPSessionDeleteCancelTests {
  @Test func aCancelledFolderDeleteStopsBeforeDeletingEverything() async throws {
    let device = SessionFixture.makeDevice()
    let folder = await device.addFolder("F", parent: SessionFixture.root)
    for index in 1...3 {
      await device.addFile("f\(index).txt", parent: folder, data: Data("x".utf8))
    }
    let session = MTPSession(device: device, scratch: TestScratch.root)

    await #expect(throws: TransportError.cancelled) {
      try await DeviceTurns.$current.withValue(CancelledTurn()) {
        try await session.delete(SessionFixture.path("/F"), in: SessionFixture.storage)
      }
    }
    #expect(await device.children(of: SessionFixture.root) == ["F"])
    #expect(await device.children(of: folder) == ["f1.txt", "f2.txt", "f3.txt"])
  }
}
