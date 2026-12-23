package com.nabrila.core

import java.io.ByteArrayOutputStream

/**
 * Writes in the header of an H.264 video (its sequence parameter set, ITU-T H.264 7.3.2.1.1)
 * which part of the coded picture is to be shown.
 */
internal object SpsCrop {
  private const val SPS = 7

  /** Profiles whose header says more about color before the size. */
  private val DETAILED = setOf(44, 83, 86, 100, 110, 118, 122, 128, 134, 135, 138, 139, 244)

  /**
   * [header] (Annex B, as an encoder hands it over) hiding [right] and [bottom] more pixels, both
   * even. Null when it is not a header this reads: the video then shows everything it holds.
   */
  fun write(header: ByteArray, right: Int, bottom: Int): ByteArray? {
    if (right < 0 || bottom < 0 || right % 2 != 0 || bottom % 2 != 0) return null
    return try {
      val start = startOf(header) ?: return null
      val end = endOf(header, start)
      val cut = crop(unescaped(header, start, end), right / 2, bottom / 2) ?: return null
      header.copyOfRange(0, start) + escaped(cut) + header.copyOfRange(end, header.size)
    } catch (_: IndexOutOfBoundsException) {
      // Shorter than it says.
      null
    }
  }

  /** [right] and [bottom] in pairs of pixels, the unit of a 4:2:0 picture coded whole. */
  private fun crop(nal: ByteArray, right: Int, bottom: Int): ByteArray? {
    val from = BitReader(nal)
    from.skip(8)
    val profile = from.bits(8)
    from.skip(16)
    from.number()
    if (profile in DETAILED) {
      if (from.number() != 1) return null
      from.number()
      from.number()
      from.skip(1)
      // Its own scaling lists: none of the encoders of a phone writes them.
      if (from.bits(1) == 1) return null
    }
    from.number()
    when (from.number()) {
      0 -> from.number()
      1 -> {
        from.skip(1)
        from.number()
        from.number()
        repeat(from.number()) { from.number() }
      }
    }
    from.number()
    from.skip(1)
    from.number()
    from.number()
    // Coded by fields: another unit.
    if (from.bits(1) == 0) return null
    from.skip(1)

    val to = BitWriter()
    for (at in 0 until from.at) to.bit(from.bitAt(at))
    // Left, right, top and bottom, as they were.
    val edges = if (from.bits(1) == 1) List(4) { from.number() } else List(4) { 0 }
    to.bit(1)
    listOf(edges[0], edges[1] + right, edges[2], edges[3] + bottom).forEach(to::number)
    // The last bit set closes the header; what follows it only completes the byte.
    var last = nal.size * 8 - 1
    while (from.bitAt(last) == 0) last--
    for (at in from.at..last) to.bit(from.bitAt(at))
    return to.bytes()
  }

  /** Where the header starts, past its `00 00 01`; null when there is none. */
  private fun startOf(data: ByteArray): Int? =
    (0..data.size - 4).firstOrNull { data.opens(it) && data[it + 3].toInt() and 0x1f == SPS }?.plus(3)

  /** Where the next unit, or the zeros before it, starts. */
  private fun endOf(data: ByteArray, start: Int): Int {
    var end = (start..data.size - 3).firstOrNull { data.opens(it) } ?: data.size
    while (end > start && data[end - 1].toInt() == 0) end--
    return end
  }

  private fun ByteArray.opens(at: Int) =
    this[at].toInt() == 0 && this[at + 1].toInt() == 0 && this[at + 2].toInt() == 1

  /** Without the `03` that keeps two zeros from looking like the start of a unit. */
  private fun unescaped(data: ByteArray, start: Int, end: Int): ByteArray {
    val out = ByteArrayOutputStream(end - start)
    var zeros = 0
    for (at in start until end) {
      val byte = data[at].toInt()
      if (zeros >= 2 && byte == 3) {
        zeros = 0
        continue
      }
      zeros = if (byte == 0) zeros + 1 else 0
      out.write(byte)
    }
    return out.toByteArray()
  }

  private fun escaped(data: ByteArray): ByteArray {
    val out = ByteArrayOutputStream(data.size + 4)
    var zeros = 0
    for (byte in data) {
      if (zeros >= 2 && byte in 0..3) {
        out.write(3)
        zeros = 0
      }
      zeros = if (byte.toInt() == 0) zeros + 1 else 0
      out.write(byte.toInt())
    }
    return out.toByteArray()
  }

  private class BitReader(private val data: ByteArray) {
    var at = 0
      private set

    fun bitAt(place: Int) = data[place shr 3].toInt() shr (7 - (place and 7)) and 1

    fun skip(count: Int) {
      at += count
    }

    fun bits(count: Int): Int {
      var value = 0
      repeat(count) { value = value shl 1 or bitAt(at++) }
      return value
    }

    /** Exp-Golomb: as many zeros as bits follow the first one. */
    fun number(): Int {
      var zeros = 0
      while (bits(1) == 0) zeros++
      return (1 shl zeros) - 1 + bits(zeros)
    }
  }

  private class BitWriter {
    private val out = ByteArrayOutputStream()
    private var byte = 0
    private var count = 0

    fun bit(value: Int) {
      byte = byte shl 1 or value
      if (++count == 8) {
        out.write(byte)
        byte = 0
        count = 0
      }
    }

    fun number(value: Int) {
      val length = 32 - (value + 1).countLeadingZeroBits()
      repeat(length - 1) { bit(0) }
      for (place in length - 1 downTo 0) bit((value + 1) shr place and 1)
    }

    fun bytes(): ByteArray {
      while (count != 0) bit(0)
      return out.toByteArray()
    }
  }
}
