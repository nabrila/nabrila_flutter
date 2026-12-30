package com.nabrila.core

import java.util.Locale
import kotlin.math.abs

/**
 * Mean and spread of the brightness of a picture, on a coarse grid, and the
 * [tints] of its parts. Enough to tell a real screen from a black, grey, green
 * or garbled one, cheap enough to run on every video.
 */
internal class Luma(val mean: Double, val spread: Double, private val tints: DoubleArray) {
  fun matches(other: Luma): Boolean {
    // A flat picture that came out flat is fine; a busy screen that came
    // out flat (all black, all grey) is not.
    if (spread > 12 && other.spread < spread * 0.25) return false
    // Colors farther from the real ones than plain grey would be: a green
    // video, or one with red and blue changed over. A player that reads the
    // colors by another standard is nowhere near that.
    val off = tints.indices.sumOf { abs(tints[it] - other.tints[it]) } / tints.size
    if (off > tints.sumOf { abs(it) } / tints.size + TINT_SLACK) return false
    return abs(mean - other.mean) <= 40
  }

  override fun toString() = "mean %.0f spread %.0f".format(Locale.ROOT, mean, spread)

  companion object {
    private const val COLUMNS = 8
    private const val ROWS = 16

    /** What the encoder may take from or add to the colors of a part, out of 255. */
    private const val TINT_SLACK = 8.0

    fun of(argb: IntArray, width: Int, height: Int): Luma {
      require(width > 0 && height > 0 && argb.size.toLong() / width.toLong() >= height.toLong()) {
        "invalid luma input: ${width}x$height for ${argb.size} pixels"
      }
      var sum = 0.0
      var squares = 0.0
      var count = 0
      val tints = DoubleArray(COLUMNS * ROWS * 2)
      val seen = IntArray(COLUMNS * ROWS)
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
          val part = y * ROWS / height * COLUMNS + x * COLUMNS / width
          tints[part * 2] += ((p shr 16) and 0xff) - l
          tints[part * 2 + 1] += (p and 0xff) - l
          seen[part]++
          x += step
        }
        y += step
      }
      val mean = sum / count
      for (i in tints.indices) if (seen[i / 2] > 0) tints[i] /= seen[i / 2].toDouble()
      return Luma(mean, kotlin.math.sqrt(maxOf(0.0, squares / count - mean * mean)), tints)
    }
  }
}
