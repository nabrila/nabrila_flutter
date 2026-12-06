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

/** How the replay records now. */
data class ReplayMode(
  /** Share of the base capture size: 1.0, 0.75 or 0.5. */
  val scale: Double,
  /** Time between frames. */
  val intervalMs: Long,
  /** No frames at all until the phone is better. */
  val paused: Boolean,
  /** Whether a video may be written: with little free disk the report goes without one. */
  val videoAllowed: Boolean,
)

/**
 * The replay's rule for a phone that struggles (T-52): it never makes the app slower to keep
 * recording. A slow capture (its average over the last frames) steps the size down, a hot phone or
 * battery saver halves size and rate, a critical temperature or low memory pauses it, and little
 * free disk drops the video. It steps back up only when captures are fast again.
 */
class ReplayGovernor(private val baseIntervalMs: Long = 1000) {
  private var averageMs = 0.0
  private var level = 0

  /** Records how long one capture took, in milliseconds. */
  fun captured(ms: Long) = captured(ms.toDouble())

  /** Records how long one capture took, in milliseconds. */
  fun captured(ms: Double) {
    if (!ms.isFinite() || ms < 0.0) return
    averageMs = if (averageMs == 0.0) ms else averageMs * 0.7 + ms * 0.3
    if (averageMs > SLOW_MS && level < 2) level++
    else if (averageMs < SLOW_MS / 2 && level > 0) level--
  }

  fun mode(signals: Signals): ReplayMode {
    val videoAllowed = signals.freeDiskBytes == null || signals.freeDiskBytes >= MIN_FREE_DISK
    if (signals.lowMemory || signals.thermal >= 3) {
      return ReplayMode(SCALES[2], baseIntervalMs * 2, paused = true, videoAllowed = videoAllowed)
    }
    val stressed = signals.powerSave || signals.thermal >= 2
    val step = if (stressed) 2 else level
    val interval = if (step >= 2) baseIntervalMs * 2 else baseIntervalMs
    return ReplayMode(SCALES[step], interval, paused = false, videoAllowed = videoAllowed)
  }

  companion object {
    /** A capture slower than this, on average, takes a step down. */
    const val SLOW_MS = 40.0
    /** Below this free disk no video is written. */
    const val MIN_FREE_DISK = 200L * 1024 * 1024
    private val SCALES = doubleArrayOf(1.0, 0.75, 0.5)
  }
}
