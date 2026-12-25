import Foundation
import os

/// Reads `Signals` from the system. Every read is best effort: a failure answers "fine".
enum DeviceSignals {
  /// Below this much memory left to the app it counts as low.
  static let lowMemoryBytes = 150 * 1024 * 1024

  static func read() -> Signals {
    let info = ProcessInfo.processInfo
    var signals = Signals()
    signals.powerSave = info.isLowPowerModeEnabled
    switch info.thermalState {
    case .nominal: signals.thermal = 0
    case .fair: signals.thermal = 1
    case .serious: signals.thermal = 2
    case .critical: signals.thermal = 3
    @unknown default: signals.thermal = 0
    }
    #if os(iOS)
    let available = os_proc_available_memory()
    signals.lowMemory = available > 0 && available < lowMemoryBytes
    #endif
    return signals
  }

  static func read(directory: URL) -> Signals {
    var signals = read()
    signals.freeDiskBytes = freeDiskBytes(directory: directory)
    return signals
  }

  static func freeDiskBytes(directory: URL) -> Int64? {
    #if os(iOS)
    let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
    return values?.volumeAvailableCapacityForImportantUsage
    #else
    let values = try? directory.resourceValues(forKeys: [.volumeAvailableCapacityKey])
    return values?.volumeAvailableCapacity.map(Int64.init)
    #endif
  }
}
