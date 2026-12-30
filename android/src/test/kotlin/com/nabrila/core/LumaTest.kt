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

  /** A white screen with a colored bar and a picture, as most apps have. */
  private val colored = picture { x, y ->
    when {
      y < 24 -> 0xff1e64dc.toInt()
      y in 40..70 && x < 48 -> 0xffe65014.toInt()
      else -> grey(255)
    }
  }

  /** [colored] as a player shows it when the encoder was given other U and V. */
  private fun played(chroma: (u: Int, v: Int) -> Pair<Int, Int>) = IntArray(w * h) {
    val p = colored[it]
    val (r, g, b) = listOf((p shr 16) and 0xff, (p shr 8) and 0xff, p and 0xff)
    val (cb, cr) = chroma(Bt709.u(r, g, b), Bt709.v(r, g, b))
    val y = 1.1644 * (Bt709.y(r, g, b) - 16)
    val (u, v) = cb - 128 to cr - 128
    val (red, green, blue) = listOf(y + 1.7927 * v, y - 0.2132 * u - 0.5329 * v, y + 2.1124 * u).map { c -> c.toInt().coerceIn(0, 255) }
    (0xff shl 24) or (red shl 16) or (green shl 8) or blue
  }

  private fun matches(got: IntArray) = Luma.of(colored, w, h).matches(Luma.of(got, w, h))

  @Test
  fun theRightColorsMatchAlsoWhenTheyComeOutWeaker() {
    assertTrue(matches(played { u, v -> u to v }))
    // What a coarse picture or a player with other numbers for the colors does.
    assertTrue(matches(played { u, v -> 128 + (u - 128) * 7 / 10 to 128 + (v - 128) * 7 / 10 }))
    assertTrue(matches(played { u, v -> u + 4 to v - 4 }))
  }

  @Test
  fun redAndBlueChangedOverDoNotMatch() {
    // Just as bright: only the colors say it.
    assertFalse(matches(played { u, v -> v to u }))
  }

  @Test
  fun aGreenOrPinkVideoDoesNotMatch() {
    // Chroma that was never written, or full.
    assertFalse(matches(played { _, _ -> 0 to 0 }))
    assertFalse(matches(played { _, _ -> 255 to 255 }))
  }
}
