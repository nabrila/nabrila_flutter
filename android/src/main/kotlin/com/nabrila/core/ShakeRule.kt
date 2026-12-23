package com.nabrila.core

/**
 * What counts as a shake, apart from the sensor so it is tested on the JVM:
 * well above gravity for most of the last half second, and for at least a
 * quarter of one, the way Square's Seismic does it; a single bump or a walk
 * does not count. Each reading speaks for half the time to its neighbors, so
 * the answer is the same whether they come ten or fifty times a second.
 */
internal class ShakeRule {
  private val times = ArrayDeque<Long>()
  private val strong = ArrayDeque<Boolean>()
  private var lastShake = Long.MIN_VALUE
  private var lastStrong = Long.MIN_VALUE

  /** [magnitude] in m/s² at [nowMs]; true once per shake. */
  fun isShake(nowMs: Long, magnitude: Float): Boolean {
    if (times.isNotEmpty() && nowMs < times.last()) reset()
    times.addLast(nowMs)
    strong.addLast(magnitude > THRESHOLD)
    if (strong.last()) lastStrong = nowMs
    while (nowMs - times.first() > WINDOW_MS) {
      times.removeFirst()
      strong.removeFirst()
    }
    val spanMs = nowMs - times.first()
    if (times.size < 4 || spanMs < WINDOW_MS / 2) return false
    if (strongMsTwice() * 2 < spanMs * 3) return false
    if (lastShake != Long.MIN_VALUE && nowMs >= lastShake && nowMs - lastShake < COOLDOWN_MS) {
      return false
    }
    lastShake = nowMs
    times.clear()
    strong.clear()
    return true
  }

  /** Something moved hard a moment before [nowMs]: worth reading closely. */
  fun stirred(nowMs: Long): Boolean =
    lastStrong != Long.MIN_VALUE && nowMs - lastStrong in 0..STIRRED_MS

  /** Forgets the readings, for when the stream stops. */
  fun reset() {
    times.clear()
    strong.clear()
    lastStrong = Long.MIN_VALUE
  }

  /** Twice the time it was strong, in ms: a gap counts once for each strong end it has. */
  private fun strongMsTwice(): Long {
    var ms = 0L
    for (i in 1 until times.size) {
      // Nobody read what happened in a longer gap.
      val gapMs = minOf(times[i] - times[i - 1], CALM_EVERY_MS)
      if (strong[i - 1]) ms += gapMs
      if (strong[i]) ms += gapMs
    }
    return ms
  }

  companion object {
    /** About 1.35 g: more than a walk, less than a real shake. */
    const val THRESHOLD = 13f
    const val WINDOW_MS = 500L
    const val COOLDOWN_MS = 1500L

    /** How often to read a phone at rest, and one that just moved. */
    const val CALM_EVERY_MS = 100L
    const val CLOSE_EVERY_MS = 20L

    /** How long after the last strong reading it is at rest again. */
    const val STIRRED_MS = 1000L
  }
}
