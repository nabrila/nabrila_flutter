package com.nabrila.core

import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertSame
import org.junit.Test

/** The same cases as `ScreenshotJpegTests.swift`: the rule is one for both systems. */
class ScreenshotJpegTest {
  @Test
  fun onlyAClearlyLighterJpegGoes() {
    for ((jpeg, png, goes) in listOf(
      Triple(208_000, 1_017_000, true), // A feed of photos.
      Triple(174_000, 414_000, true), // A real screen with one photo.
      Triple(600_000, 1_000_000, true),
      Triple(600_001, 1_000_000, false),
      Triple(150_000, 250_000, true),
      Triple(149_000, 248_000, false), // 60%, and 99 KB less.
      Triple(209_000, 303_000, false),
      Triple(198_000, 183_000, false), // A list of text.
      Triple(0, 99_999, false),
    )) {
      assertEquals("$jpeg next to $png", goes, ScreenshotJpeg.isClearlyLighter(jpeg, png))
    }
  }

  @Test
  fun aPngThatCannotSaveEnoughIsNotEvenTried() {
    assertEquals(false, ScreenshotJpeg.mayPay(80_000))
    assertEquals(false, ScreenshotJpeg.mayPay(100_000))
    assertEquals(true, ScreenshotJpeg.mayPay(100_001))
  }

  @Test
  fun whatCannotBeMadeLeavesThePng() {
    // Pixels that do not match the size, a see-through one, and no Android to encode with.
    assertNull(ScreenshotJpeg.insteadOf(900_000, ByteArray(15), 2, 2))
    assertNull(ScreenshotJpeg.insteadOf(900_000, ByteArray(16), 2, 2))
    assertNull(ScreenshotJpeg.insteadOf(900_000, ByteArray(0), 0, 0))
    assertNull(ScreenshotJpeg.insteadOf(900_000, ByteArray(16) { 0xff.toByte() }, 2, 2))
  }

  @Test
  fun anEdgeCutByRoundingRepeatsThePixelNextToIt() {
    // 3x3, where the last column and row are half painted, as on a screen of 662.6 pixels wide.
    val solid = pixels(1, 2, 3, 4, 5, 6, 7, 8, 9)
    val cut = solid.copyOf().also { for (at in listOf(2, 5, 6, 7, 8)) it[at * 4 + 3] = 64 }
    assertArrayEquals(pixels(1, 2, 2, 4, 5, 5, 4, 5, 5), solidPixels(cut, 3, 3))
    assertSame(solid, solidPixels(solid, 3, 3))
    for (inside in listOf(0, 1, 3, 4)) {
      assertNull(solidPixels(cut.copyOf().also { it[inside * 4 + 3] = 254.toByte() }, 3, 3))
    }
    assertNull(solidPixels(ByteArray(4), 1, 1))
  }

  @Test
  fun aJpegKeepsOnlyItsPicture() {
    val start = bytes(0xff, 0xd8)
    val jfif = segment(0xe0, 1, 2, 3)
    val table = segment(0xdb, 4, 5)
    val frame = segment(0xc0, 6, 7)
    val scan = bytes(0xff, 0xda, 0, 3, 8, 0xff, 0xe1, 0, 9, 0xff, 0xd9)
    val exif = segment(0xe1, 69, 120, 105, 102)
    val profile = segment(0xe2, 73, 67, 67)
    val photoshop = segment(0xed, 1)
    val comment = segment(0xfe, 104, 105)
    assertArrayEquals(
      start + jfif + table + frame + scan,
      bareJpeg(start + jfif + exif + profile + photoshop + table + comment + frame + scan),
    )
    // Adobe's note changes how the colors are read: nothing to take out safely.
    assertNull(bareJpeg(start + segment(0xee, 65) + table + scan))
    for (broken in listOf(bytes(), start, start + jfif, start + bytes(0xff, 0xe1, 0xff, 0xff, 1), bytes(1, 2, 3, 4, 5))) {
      assertNull(bareJpeg(broken))
    }
  }

  private fun pixels(vararg grays: Int) = grays.map { bytes(it, it, it, 0xff) }.reduce(ByteArray::plus)

  private fun bytes(vararg values: Int) = ByteArray(values.size) { values[it].toByte() }

  private fun segment(marker: Int, vararg body: Int) = bytes(0xff, marker, 0, body.size + 2, *body)
}
