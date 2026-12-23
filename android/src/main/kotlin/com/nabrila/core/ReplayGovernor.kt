package com.nabrila.core

/** What the phone says right now; read by [DeviceSignals] on a device, made up in tests. */
data class Signals(
  val lowMemory: Boolean = false,
  val powerSave: Boolean = false,
  /** 0 nominal, 1 fair, 2 serious, 3 critical (iOS `thermalState`, Android thermal status mapped). */
  val thermal: Int = 0,
  /** Free bytes on the app's disk, or `null` when the system does not say. */
  val freeDiskBytes: Long? = null,
)

/**
 * What holds the replay back: captures that take long on this phone, battery saver, heat, or little
 * memory.
 */
enum class PaceReason { SLOW, BATTERY, HEAT, MEMORY }

/** How the replay records now. */
data class ReplayMode(
  /** Share of the full capture size: 1 or 2/3. */
  val scale: Double,
  /** Time between frames. */
  val intervalMs: Long,
  /** No frames at all until the phone is better. */
  val paused: Boolean,
  /** Whether a video may be written: with little free disk the report goes without one. */
  val videoAllowed: Boolean,
  /**
   * Why it records with less than phones like this one usually can, or `null` when nothing holds it
   * back.
   */
  val why: PaceReason? = null,
  /** How long each capture was taking when that made it record less. */
  val tookMs: Int? = null,
)

/**
 * What a phone keeps up with: its [step], 0 being the one that records the most, and its [patience],
 * how many captures in a row it has to do well before it tries the step above. Kept between runs, so
 * a phone does not have to find it out again every time.
 */
data class Pace(val step: Int, val patience: Int)

/**
 * What a step records with: the share of the full size of its pictures, and how many times the usual
 * wait there is between two of them.
 */
data class PaceStep(val scale: Double, val wait: Int)

/**
 * The replay's rule for a phone that struggles (T-52): it never makes the app slower to keep
 * recording. Captures that take long lower the size once and then the rate, a hot phone or battery
 * saver takes the lowest rate, a critical temperature or low memory pauses it, and little free disk
 * drops the video.
 *
 * It never goes below a size that can be read. The movement between two pictures is measured, so
 * fewer of them hardly show, and smaller ones do: against the real screen, 16 pictures at 1x look
 * more alike than 40 at half that size. And on a phone that is busy drawing the app a smaller one
 * takes as long (architecture.md, section 3.18).
 *
 * One slow capture is not a slow phone: the first one after the app opens pays for what the others
 * reuse, and any phone trips now and then. What counts is what they usually take, the middle one of
 * the last five (T-65).
 *
 * It learns what the phone keeps up with (T-66). Fast captures try the step above, and each time
 * that fails the next try waits twice as long, so a phone does not go up and down all day. What it
 * learned starts the next run, but with little patience: after a bad day a few good captures are
 * enough to climb back.
 *
 * The same rule, constants and shared vectors as in Swift and Dart.
 */
class ReplayGovernor(private val baseIntervalMs: Long = 1000) {
  private var usual = usualStep(PhoneClass.NORMAL)
  private var step = usual
  private var patience = LEAST_PATIENCE

  /** What the last captures took, all of them at this step. */
  private val took = ArrayDeque<Double>()

  /** What they were taking when the phone went a step down. */
  private var slowness: Int? = null

  /** Captures since the last step, and whether that step was a try upwards. */
  private var since = 0
  private var trying = false
  private var measured = false

  /** What to remember for the next run; `null` while it learned nothing. */
  val pace: Pace? get() = if (measured) Pace(step, patience) else null

  /**
   * Says where to begin: what the phone kept up with the [last] time or, when nobody knows, the
   * usual of its class. Once there are captures they know better, and only the class is taken.
   */
  fun begin(phone: PhoneClass, last: Pace? = null) {
    usual = usualStep(phone)
    if (measured) return
    step = (last?.step ?: usual).coerceIn(0, STEPS.size - 1)
    patience = (last?.patience ?: LEAST_PATIENCE).coerceIn(LEAST_PATIENCE, MOST_PATIENCE_AT_START)
  }

  /**
   * Records how long one capture took, in milliseconds, on a phone that said [signals]. A phone
   * under stress takes them at another step, which says nothing about its own.
   */
  fun captured(ms: Double, signals: Signals = Signals()) {
    if (!ms.isFinite() || ms < 0.0 || stress(signals) != null) return
    measured = true
    since++
    took.addLast(ms)
    if (took.size > SEEN) took.removeFirst()
    if (trying && since >= HELD_AFTER) {
      trying = false
      patience = LEAST_PATIENCE
    }
    // Between two captures in the middle, the one that takes no step.
    val sorted = took.sorted()
    val least = sorted[(sorted.size - 1) / 2]
    val most = sorted[sorted.size / 2]
    if (since > 1 && step < STEPS.size - 1 && least > limit(step)) {
      if (trying) patience = minOf(patience * 2, MOST_PATIENCE)
      slowness = whole(least)
      move(1)
    } else if (step > 0 && since >= patience && most < room(step)) {
      move(-1)
    } else if (since > 1 && slowness == null) {
      slowness = whole(least)
    }
  }

  private fun move(by: Int) {
    step += by
    trying = by < 0
    since = 0
    took.clear()
  }

  fun mode(signals: Signals): ReplayMode {
    val stress = stress(signals)
    val now = if (stress == null) STEPS[step] else STEPS.last()
    val slow = stress == null && step > usual
    return ReplayMode(
      scale = now.scale,
      intervalMs = baseIntervalMs * now.wait,
      paused = signals.lowMemory || signals.thermal >= 3,
      videoAllowed = signals.freeDiskBytes == null || signals.freeDiskBytes >= MIN_FREE_DISK,
      why = if (slow) PaceReason.SLOW else stress,
      tookMs = if (slow) slowness else null,
    )
  }

  companion object {
    /**
     * The most of a second a phone may spend on a picture. One that takes longer goes a step down,
     * where it may take as much of a longer wait.
     */
    const val SLOW_MS = 40.0

    /** Below this free disk no video is written. */
    const val MIN_FREE_DISK = 200L * 1024 * 1024

    /** 1.5x density, 1x, and then 1x less often. */
    val STEPS = listOf(PaceStep(1.0, 1), PaceStep(2.0 / 3, 1), PaceStep(2.0 / 3, 2), PaceStep(2.0 / 3, 4))

    /**
     * Captures in a row that let a phone try the step above: at first, at the most, and at the most
     * when the app opens.
     */
    const val LEAST_PATIENCE = 2
    const val MOST_PATIENCE = 32
    const val MOST_PATIENCE_AT_START = 4

    /** Captures after which a step up is there to stay. */
    const val HELD_AFTER = 16

    /** How many of the last captures say what one usually takes. */
    private const val SEEN = 5

    /** The step where a phone of each class begins when nobody knows how it did before. */
    fun usualStep(phone: PhoneClass): Int = when (phone) {
      PhoneClass.HIGH -> 0
      PhoneClass.NORMAL -> 1
      PhoneClass.LOW -> 2
    }

    /** A clock gone mad says nothing worth a crash. */
    private fun whole(ms: Double): Int = Math.round(minOf(ms, 86_400_000.0)).toInt()

    /** The most a capture may take at a step. */
    private fun limit(step: Int) = SLOW_MS * STEPS[step].wait

    /**
     * What a capture takes, at the most, on a phone that has room for the step above: the same
     * picture more often, or a larger one that takes longer.
     */
    private fun room(step: Int) =
      limit(step - 1) * if (STEPS[step - 1].scale == STEPS[step].scale) 0.75 else 0.5

    private fun stress(signals: Signals): PaceReason? = when {
      signals.lowMemory -> PaceReason.MEMORY
      signals.thermal >= 2 -> PaceReason.HEAT
      signals.powerSave -> PaceReason.BATTERY
      else -> null
    }
  }
}
