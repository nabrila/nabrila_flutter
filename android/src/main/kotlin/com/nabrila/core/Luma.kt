package com.nabrila.core

import java.util.Locale

/**
 * Mean and spread of the brightness of a picture, on a coarse grid. Enough
 * to tell a real screen from a black, grey or garbled one, cheap enough to
 * run on every video.
 */
internal data class Luma(val mean: Double, val spread: Double) {
  fun matches(other: Luma): Boolean {
    // A flat picture that came out flat is fine; a busy screen that came
    // out flat (all black, all grey) is not.
    if (spread > 12 && other.spread < spread * 0.25) return false
    return kotlin.math.abs(mean - other.mean) <= 40
  }

  override fun toString() = "mean %.0f spread %.0f".format(Locale.ROOT, mean, spread)

  companion object {
    fun of(argb: IntArray, width: Int, height: Int): Luma {
      require(width > 0 && height > 0 && argb.size.toLong() / width.toLong() >= height.toLong()) {
        "invalid luma input: ${width}x$height for ${argb.size} pixels"
      }
      var sum = 0.0
      var squares = 0.0
      var count = 0
      val step = maxOf(1, minOf(width, height) / 48)
      var y = 0
      while (y < height) {
        var x = 0
        while (x < width) {
          val p = argb[y * width + x]
          val l = 0.299 * ((p shr 16) and 0xff) + 0.587 * ((p shr 8) and 0xff) + 0.114 * (p and 0xff)
          sum += l
          squares += l * l
          count++
          x += step
        }
        y += step
      }
      val mean = sum / count
      return Luma(mean, kotlin.math.sqrt(maxOf(0.0, squares / count - mean * mean)))
    }
  }
}
