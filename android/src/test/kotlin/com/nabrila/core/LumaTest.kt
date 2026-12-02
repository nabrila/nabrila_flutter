package com.nabrila.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

class LumaTest {
  private val w = 96
  private val h = 96

  private fun picture(pixel: (x: Int, y: Int) -> Int) =
    IntArray(w * h) { pixel(it % w, it / w) }

  private fun grey(level: Int) = (0xff shl 24) or (level shl 16) or (level shl 8) or level

  private val black = picture { _, _ -> grey(0) }
  private val white = picture { _, _ -> grey(255) }

  /** A screen with text: stripes of black and white. */
  private val busy = picture { _, y -> if ((y / 4) % 2 == 0) grey(0) else grey(255) }

  @Test
  fun aFlatPictureHasNoSpread() {
    val luma = Luma.of(white, w, h)
    assertEquals(255.0, luma.mean, 0.5)
    assertEquals(0.0, luma.spread, 0.5)
  }

  @Test
  fun aPictureMatchesItself() {
    assertTrue(Luma.of(busy, w, h).matches(Luma.of(busy, w, h)))
    assertTrue(Luma.of(black, w, h).matches(Luma.of(black, w, h)))
  }

  @Test
  fun aBusyScreenThatCameOutFlatDoesNotMatch() {
    // The encoder bug it guards against: frames in, a grey video out.
    val grey = picture { _, _ -> grey(128) }
    assertFalse(Luma.of(busy, w, h).matches(Luma.of(grey, w, h)))
  }

  @Test
  fun aPictureMuchDarkerDoesNotMatch() {
    assertFalse(Luma.of(white, w, h).matches(Luma.of(black, w, h)))
  }
}
