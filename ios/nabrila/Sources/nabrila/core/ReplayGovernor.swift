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

/// What holds the replay back: captures that take long on this phone, battery saver, heat, or little
/// memory.
enum PaceReason: String {
  case slow, battery, heat, memory
}

/// How the replay records now.
struct ReplayMode: Equatable {
  /// Share of the full capture size: 1 or 2/3.
  var scale: Double
  var intervalMs: Int
  /// No frames at all until the phone is better.
  var paused: Bool
  /// Whether a video may be written: with little free disk the report goes without one.
  var videoAllowed: Bool
  /// Why it records with less than phones like this one usually can, or `nil` when nothing holds it
  /// back.
  var why: PaceReason? = nil
  /// How long each capture was taking when that made it record less.
  var tookMs: Int? = nil
}

/// What a phone keeps up with: its `step`, 0 being the one that records the most, and its
/// `patience`, how many captures in a row it has to do well before it tries the step above. Kept
/// between runs, so a phone does not have to find it out again every time.
struct Pace: Equatable {
  var step: Int
  var patience: Int
}

/// The replay's rule for a phone that struggles (T-52): it never makes the app slower to keep
/// recording. Captures that take long lower the size once and then the rate, a hot phone or Low
/// Power Mode takes the lowest rate, a critical temperature or low memory pauses it, and little free
/// disk drops the video.
///
/// It never goes below a size that can be read. The movement between two pictures is measured, so
/// fewer of them hardly show, and smaller ones do: against the real screen, 16 pictures at 1x look
/// more alike than 40 at half that size. And on a phone that is busy drawing the app a smaller one
/// takes as long (architecture.md, section 3.18).
///
/// One slow capture is not a slow phone: the first one after the app opens pays for what the
/// others reuse, and any phone trips now and then. What counts is what they usually take, the middle
/// one of the last five (T-65).
///
/// It learns what the phone keeps up with (T-66). Fast captures try the step above, and each time
/// that fails the next try waits twice as long, so a phone does not go up and down all day. What it
/// learned starts the next run, but with little patience: after a bad day a few good captures are
/// enough to climb back.
///
/// Where a smaller picture costs the main thread just as much (`sizeLowersCost` false: React
/// Native on iOS, where `drawHierarchy` converts the whole screen at its own scale whatever the
/// size asked for), the size never changes and only the rate does.
///
/// The same rule, constants and shared vectors as in Kotlin and Dart.
final class ReplayGovernor {
  /// What a step records with: the share of the full size of its pictures, and how many times the
  /// usual wait there is between two of them.
  typealias Step = (scale: Double, wait: Int)

  /// The most of a second a phone may spend on a picture. One that takes longer goes a step down,
  /// where it may take as much of a longer wait.
  static let slowMs = 40.0
  /// Below this free disk no video is written.
  static let minFreeDisk: Int64 = 200 * 1024 * 1024
  /// 1.5x density, 1x, and then 1x less often.
  static let steps: [Step] = [(1, 1), (2.0 / 3, 1), (2.0 / 3, 2), (2.0 / 3, 4)]
  /// Where the size saves nothing.
  static let stepsOfOneSize: [Step] = [(1, 1), (1, 2), (1, 4)]
  /// Captures in a row that let a phone try the step above: at first, at the most, and at the most
  /// when the app opens.
  static let leastPatience = 2
  static let mostPatience = 32
  static let mostPatienceAtStart = 4
  /// Captures after which a step up is there to stay.
  static let heldAfter = 16
  /// How many of the last captures say what one usually takes.
  private static let seen = 5

  private let baseIntervalMs: Int
  private let steps: [Step]
  private var usual = ReplayGovernor.usualStep(.normal)
  private var step = ReplayGovernor.usualStep(.normal)
  private var patience = ReplayGovernor.leastPatience
  /// What the last captures took, all of them at this step.
  private var took: [Double] = []
  /// What they were taking when the phone went a step down.
  private var slowness: Int?
  /// Captures since the last step, and whether that step was a try upwards.
  private var since = 0
  private var trying = false
  private var measured = false

  init(baseIntervalMs: Int = 1000, sizeLowersCost: Bool = true) {
    self.baseIntervalMs = baseIntervalMs
    steps = sizeLowersCost ? Self.steps : Self.stepsOfOneSize
  }

  /// The step where a phone of each class begins when nobody knows how it did before.
  static func usualStep(_ phone: PhoneClass) -> Int {
    switch phone {
    case .high: return 0
    case .normal: return 1
    case .low: return 2
    }
  }

  /// What to remember for the next run; `nil` while it learned nothing.
  var pace: Pace? { measured ? Pace(step: step, patience: patience) : nil }

  /// Says where to begin: what the phone kept up with the `last` time or, when nobody knows, the
  /// usual of its class. Once there are captures they know better, and only the class is taken.
  func begin(_ phone: PhoneClass, last: Pace? = nil) {
    usual = Self.usualStep(phone)
    if measured { return }
    step = min(max(last?.step ?? usual, 0), steps.count - 1)
    patience = min(max(last?.patience ?? Self.leastPatience, Self.leastPatience), Self.mostPatienceAtStart)
  }

  /// Records how long one capture took, in milliseconds, on a phone that said `signals`. A phone
  /// under stress takes them at another step, which says nothing about its own.
  func captured(_ ms: Double, _ signals: Signals = Signals()) {
    guard ms.isFinite, ms >= 0, Self.stress(signals) == nil else { return }
    measured = true
    since += 1
    took.append(ms)
    if took.count > Self.seen { took.removeFirst() }
    if trying && since >= Self.heldAfter {
      trying = false
      patience = Self.leastPatience
    }
    // Between two captures in the middle, the one that takes no step.
    let sorted = took.sorted()
    let least = sorted[(sorted.count - 1) / 2]
    let most = sorted[sorted.count / 2]
    if since > 1 && step < steps.count - 1 && least > limit(step) {
      if trying { patience = min(patience * 2, Self.mostPatience) }
      slowness = Self.whole(least)
      move(1)
    } else if step > 0 && since >= patience && most < room(step) {
      move(-1)
    } else if since > 1 && slowness == nil {
      slowness = Self.whole(least)
    }
  }

  /// A clock gone mad says nothing worth a crash.
  private static func whole(_ ms: Double) -> Int { Int(min(ms, 86_400_000).rounded()) }

  /// The most a capture may take at a step.
  private func limit(_ step: Int) -> Double { Self.slowMs * Double(steps[step].wait) }

  /// What a capture takes, at the most, on a phone that has room for the step above: the same picture
  /// more often, or a larger one that takes longer.
  private func room(_ step: Int) -> Double {
    limit(step - 1) * (steps[step - 1].scale == steps[step].scale ? 0.75 : 0.5)
  }

  private func move(_ by: Int) {
    step += by
    trying = by < 0
    since = 0
    took.removeAll()
  }

  func mode(_ signals: Signals) -> ReplayMode {
    let stress = Self.stress(signals)
    let now = stress == nil ? steps[step] : steps[steps.count - 1]
    let slow = stress == nil && step > usual
    return ReplayMode(
      scale: now.scale, intervalMs: baseIntervalMs * now.wait,
      paused: signals.lowMemory || signals.thermal >= 3,
      videoAllowed: signals.freeDiskBytes.map { $0 >= Self.minFreeDisk } ?? true,
      why: slow ? .slow : stress, tookMs: slow ? slowness : nil)
  }

  private static func stress(_ signals: Signals) -> PaceReason? {
    if signals.lowMemory { return .memory }
    if signals.thermal >= 2 { return .heat }
    return signals.powerSave ? .battery : nil
  }
}
