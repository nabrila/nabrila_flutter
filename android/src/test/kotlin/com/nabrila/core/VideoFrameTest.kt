package com.nabrila.core

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Test

class VideoFrameTest {
  @Test
  fun `gives the encoder whole blocks and shows the picture to the pixel`() {
    // The screens of a Pixel at 1x and at 1.5x.
    val small = VideoFrame(411, 914)
    assertEquals(listOf(416, 928), listOf(small.codedWidth, small.codedHeight))
    assertEquals(listOf(412, 914), listOf(small.shownWidth, small.shownHeight))
    val sharp = VideoFrame(618, 1372)
    assertEquals(listOf(624, 1376), listOf(sharp.codedWidth, sharp.codedHeight))
    assertEquals(listOf(618, 1372), listOf(sharp.shownWidth, sharp.shownHeight))
  }

  @Test
  fun `leaves a picture of whole blocks as it is`() {
    val whole = VideoFrame(16, 32)
    assertEquals(listOf(16, 32), listOf(whole.codedWidth, whole.codedHeight))
    assertEquals(listOf(16, 32), listOf(whole.shownWidth, whole.shownHeight))
    val pixels = IntArray(16 * 32) { it }
    whole.fill(pixels)
    assertArrayEquals(IntArray(16 * 32) { it }, pixels)
  }

  @Test
  fun `repeats the last column and the last row over the rest`() {
    val frame = VideoFrame(14, 13)
    val pixels = IntArray(16 * 16)
    for (y in 0 until 13) for (x in 0 until 14) pixels[y * 16 + x] = y * 100 + x
    frame.fill(pixels)
    for (y in 0 until 16) for (x in 0 until 16) {
      assertEquals("at $x, $y", minOf(y, 12) * 100 + minOf(x, 13), pixels[y * 16 + x])
    }
  }
}
