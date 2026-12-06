package com.nabrila.core

/**
 * What counts as a shake, apart from the sensor so it is tested on the JVM:
 * most of the readings of the last half second well above gravity, over at
 * least a quarter of a second, the way Square's Seismic does it; a single
 * bump or a walk does not count.
 */
internal class ShakeRule {
  private val times = ArrayDeque<Long>()
  private val strong = ArrayDeque<Boolean>()
  private var lastShake = Long.MIN_VALUE

  /** [magnitude] in m/s² at [nowMs]; true once per shake. */
  fun isShake(nowMs: Long, magnitude: Float): Boolean {
    if (times.isNotEmpty() && nowMs < times.last()) {
      times.clear()
      strong.clear()
    }
    times.addLast(nowMs)
    strong.addLast(magnitude > THRESHOLD)
    while (times.isNotEmpty() && nowMs - times.first() > WINDOW_MS) {
      times.removeFirst()
      strong.removeFirst()
    }
    if (times.size < 4 || nowMs - times.first() < WINDOW_MS / 2) return false
    if (strong.count { it } * 4 < times.size * 3) return false
    if (lastShake != Long.MIN_VALUE && nowMs >= lastShake && nowMs - lastShake < COOLDOWN_MS) {
      return false
    }
    lastShake = nowMs
    times.clear()
    strong.clear()
    return true
  }

  /** Forgets the readings, for when the stream stops. */
  fun reset() {
    times.clear()
    strong.clear()
  }

  companion object {
    /** About 1.35 g: more than a walk, less than a real shake. */
    const val THRESHOLD = 13f
    const val WINDOW_MS = 500L
    const val COOLDOWN_MS = 1500L
  }
}
