import DeviceKit

/// Connects to one address that overlap: the reconnect pass runs outside the gate, beside a
/// user's connect to the same address.
extension WirelessADB {
  /// Counts a connect to `endpoint` as under way, and returns its place among those started.
  func beginAttempt(_ endpoint: WirelessEndpoint) -> UInt64 {
    attempts[endpoint, default: 0] += 1
    attemptStarts[endpoint, default: 0] += 1
    return attemptStarts[endpoint, default: 0]
  }

  func endAttempt(_ endpoint: WirelessEndpoint) {
    let left = attempts[endpoint, default: 1] - 1
    attempts[endpoint] = left > 0 ? left : nil
  }

  /// Drops what adb keeps at `endpoint` after a failed connect, unless another connect to it is
  /// under way or began after this one: that one decides, and may have the device connected.
  func dropUnlessShared(_ endpoint: WirelessEndpoint, started: UInt64) async {
    guard attempts[endpoint, default: 0] <= 1, attemptStarts[endpoint] == started else { return }
    await drop(endpoint)
  }
}
