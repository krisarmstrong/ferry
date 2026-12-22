import DeviceKit
import DeviceKitTestSupport
import FerryIPC
import Foundation
import Testing

@testable import FerryAgentCore

/// A delete names an item, not a path: what the device has at the path now may be another item.
@Suite(.timeLimit(.minutes(1)))
struct AgentDeleteKindTests {
  /// The file FileProvider deletes was replaced on the device by an empty folder of the same
  /// name. The file is gone, so the delete is done, and the folder Finder never saw stays.
  @Test func aDeleteOfAFileLeavesTheFolderNowInItsPlace() async throws {
    let device = await makeDevice("A")
    let storage = storageID(device)
    let report = try path("/report")
    try await device.seed(report, in: storage, contents: Data("one".utf8))
    let harness = try AgentHarness(devices: [device])
    defer { harness.finish() }
    _ = await harness.manager.waitForCalls(1)
    let domain = domainID(device)
    let file = try await harness.id(report, in: domain)
    // FileProvider knows the item as a file, as the agent reported it.
    guard
      case .entry(let seen) = await harness.service.handle(
        .item(domain: domain, id: file), file: nil)
    else { throw TransportError.unknownItem }
    #expect(seen.item.kind == .file)

    try await device.delete(report, in: storage, expecting: nil)
    _ = try await device.makeFolder(report, in: storage)

    let reply = await harness.service.handle(
      .delete(domain: domain, id: file, base: nil, recursive: false), file: nil)

    #expect(reply == .done)
    #expect(try await device.item(at: report, in: storage).kind == .folder)
  }
}
