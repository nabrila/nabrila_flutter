package com.nabrila.core

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test

/** Every pair was made by ffmpeg, which cut the same videos with its `h264_metadata` filter. */
class SpsCropTest {
  private fun bytes(hex: String) = hex.chunked(2).map { it.toInt(16).toByte() }.toByteArray()

  private fun hex(bytes: ByteArray?) = bytes?.joinToString("") { "%02x".format(it) }

  private fun cut(sps: String, right: Int, bottom: Int) = hex(SpsCrop.write(bytes("00000001$sps"), right, bottom))

  @Test
  fun `cuts the header of an Android encoder`() {
    assertEquals(
      "000000016742c0298d6819073ee22420202020f08846a0",
      cut("6742c0298d6819073a420202020f08846a", 4, 14),
    )
  }

  @Test
  fun `cuts headers of the baseline, main and high profiles`() {
    assertEquals(
      "000000016742c016d901a075ee23011000000300100000030020f162e480",
      cut("6742c016d901a075b011000003000100000300020f162e48", 4, 14),
    )
    assertEquals(
      "00000001674d4016eca0d03af71180880000030008000003001078b16cb0",
      cut("674d4016eca0d03ad80880000003008000000301078b16cb", 4, 14),
    )
    assertEquals(
      "0000000167640016acd941a075ee23011000000300100000030020f162d960",
      cut("67640016acd941a075b011000003000100000300020f162d96", 4, 14),
    )
    // An Apple encoder: nothing after the size.
    assertEquals("000000012764001fac5681a075ee21", cut("2764001fac5681a07590", 4, 14))
  }

  @Test
  fun `adds to what a header already hides`() {
    // 1080 lines: 8 of the 1088 coded were hidden, and 14 are now.
    assertEquals(
      "0000000167640028acd940780227b88c044000000300400000030083c60c6580",
      cut("67640028acd940780227e5c044000003000400000300083c60c658", 4, 6),
    )
  }

  @Test
  fun `keeps what comes before and after the header`() {
    val pps = "0000000168ce3c80"
    assertEquals("000000012764001fac5681a075ee21$pps", cut("2764001fac5681a07590$pps", 4, 14))
    val both = bytes("${pps}000000012764001fac5681a07590")
    assertEquals("${pps}000000012764001fac5681a075ee21", hex(SpsCrop.write(both, 4, 14)))
  }

  @Test
  fun `leaves alone what it does not read`() {
    val sps = bytes("000000012764001fac5681a07590")
    assertNull("an odd cut", SpsCrop.write(sps, 3, 14))
    assertNull("nothing", SpsCrop.write(ByteArray(0), 4, 14))
    assertNull("another unit", SpsCrop.write(bytes("0000000168ce3c80"), 4, 14))
    // 4:4:4 color.
    assertNull(cut("67f4001f91968100a0", 4, 14))
    for (length in 5 until sps.size - 4) {
      // Cut anywhere, it never throws.
      SpsCrop.write(sps.copyOf(length), 4, 14)
    }
    SpsCrop.write(ByteArray(64) { if (it == 2) 1 else if (it == 3) 0x67 else 0 }, 4, 14)
  }
}
