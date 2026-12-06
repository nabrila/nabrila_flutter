import Foundation

/// What the phone says right now; read by `DeviceSignals` on a device, made up in tests.
struct Signals: Equatable {
  var lowMemory = false
  var powerSave = false
  /// 0 nominal, 1 fair, 2 serious, 3 critical.
  var thermal = 0
  /// Free bytes on the app's disk, or `nil` when the system does not say.
  var freeDiskBytes: Int64? = nil
}

/// How the replay records now.
struct ReplayMode: Equatable {
  /// Share of the base capture size: 1.0, 0.75 or 0.5.
  var scale: Double
  var intervalMs: Int
  /// No frames at all until the phone is better.
  var paused: Bool
  /// Whether a video may be written: with little free disk the report goes without one.
  var videoAllowed: Bool
}

/// The replay's rule for a phone that struggles (T-52): it never makes the app slower to keep
/// recording. A slow capture (its average over the last frames) steps the size down, a hot phone
/// or Low Power Mode halves size and rate, a critical temperature or low memory pauses it, and
/// little free disk drops the video. It steps back up only when captures are fast again.
///
/// Where a smaller picture costs the main thread just as much (`sizeLowersCost` false: React
/// Native on iOS, where `drawHierarchy` converts the whole screen at its own scale whatever the
/// size asked for), a slow capture spaces the frames instead (1x, 1.5x, 2x the interval) and keeps
/// the size: the same captures per second as the size steps, at full size.
final class ReplayGovernor {
  /// A capture slower than this, on average, takes a step down.
  static let slowMs = 40.0
  /// Below this free disk no video is written.
  static let minFreeDisk: Int64 = 200 * 1024 * 1024
  private static let scales = [1.0, 0.75, 0.5]
  /// The interval of each slow step, in halves of the base one, when the size saves nothing.
  private static let spacingHalves = [2, 3, 4]

  private let baseIntervalMs: Int
  private let sizeLowersCost: Bool
  private var averageMs = 0.0
  private var level = 0

  init(baseIntervalMs: Int = 1000, sizeLowersCost: Bool = true) {
    self.baseIntervalMs = baseIntervalMs
    self.sizeLowersCost = sizeLowersCost
  }

  /// Records how long one capture took, in milliseconds.
  func captured(_ ms: Double) {
    guard ms.isFinite, ms >= 0 else { return }
    averageMs = averageMs == 0 ? ms : averageMs * 0.7 + ms * 0.3
    if averageMs > Self.slowMs && level < 2 {
      level += 1
    } else if averageMs < Self.slowMs / 2 && level > 0 {
      level -= 1
    }
  }

  func mode(_ signals: Signals) -> ReplayMode {
    let videoAllowed = signals.freeDiskBytes.map { $0 >= Self.minFreeDisk } ?? true
    if signals.lowMemory || signals.thermal >= 3 {
      return ReplayMode(
        scale: Self.scales[2], intervalMs: baseIntervalMs * 2, paused: true, videoAllowed: videoAllowed)
    }
    let stressed = signals.powerSave || signals.thermal >= 2
    if !sizeLowersCost && !stressed {
      return ReplayMode(
        scale: Self.scales[0], intervalMs: baseIntervalMs * Self.spacingHalves[level] / 2,
        paused: false, videoAllowed: videoAllowed)
    }
    let step = stressed ? 2 : level
    return ReplayMode(
      scale: Self.scales[step], intervalMs: step >= 2 ? baseIntervalMs * 2 : baseIntervalMs,
      paused: false, videoAllowed: videoAllowed)
  }
}
