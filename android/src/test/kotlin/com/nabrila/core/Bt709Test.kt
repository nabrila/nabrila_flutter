package com.nabrila.core

import kotlin.math.abs
import kotlin.math.roundToInt
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test

class Bt709Test {
  /** Back to RGB, the way a player does it. */
  private fun shown(r: Int, g: Int, b: Int): List<Int> {
    val y = 1.1644 * (Bt709.y(r, g, b) - 16)
    val u = Bt709.u(r, g, b) - 128
    val v = Bt709.v(r, g, b) - 128
    return listOf(y + 1.7927 * v, y - 0.2132 * u - 0.5329 * v, y + 2.1124 * u).map { it.roundToInt() }
  }

  @Test
  fun `gives back the colors of the app`() {
    for (r in 0..255 step 15) for (g in 0..255 step 15) for (b in 0..255 step 15) {
      val seen = shown(r, g, b)
      listOf(r, g, b).zip(seen).forEach { (was, now) ->
        assertTrue("($r, $g, $b) came out as $seen", abs(was - now) <= 4)
      }
    }
  }

  @Test
  fun `keeps grays without any tint, black and white included`() {
    for (gray in 0..255) {
      assertEquals(128, Bt709.u(gray, gray, gray))
      assertEquals(128, Bt709.v(gray, gray, gray))
    }
    assertEquals(16, Bt709.y(0, 0, 0))
    assertEquals(235, Bt709.y(255, 255, 255))
  }
}
