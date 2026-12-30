package com.nabrila.core

import java.nio.Buffer
import java.nio.ByteBuffer

/** One plane of the picture an encoder reads: its memory, and how far apart its rows and its samples are. */
internal open class YuvPlane(private val bytes: ByteBuffer, val rowStride: Int, val pixelStride: Int) {
  // Moves over the same memory, so the position of the encoder's own buffer stays where it was.
  private val rows = bytes.duplicate()

  // As a Buffer: ByteBuffer has a `position` of its own only from Android 9 on.
  private val place: Buffer = rows

  val size get() = bytes.limit()

  fun get(at: Int) = bytes.get(at)

  open fun put(at: Int, sample: Byte) {
    bytes.put(at, sample)
  }

  open fun put(at: Int, from: ByteArray, start: Int, count: Int) {
    place.position(at)
    rows.put(from, start, count)
  }
}

/**
 * RGB to limited-range YUV 4:2:0 into the encoder's own planes, honoring
 * their strides (each vendor lays them out differently). Chroma is the
 * average of each 2x2 block, so thin colored text stays clean.
 *
 * Each row is made in an array and copied at once: a checked write into the
 * encoder's memory for every sample took most of the time of a video. Bytes
 * between samples and after a row are never written. One writer serves all
 * the pictures of a video.
 */
internal class YuvWriter(private val width: Int, private val height: Int) {
  private val half = width / 2
  private val line = ByteArray(width)

  fun write(argb: IntArray, y: YuvPlane, u: YuvPlane, v: YuvPlane) {
    if (y.pixelStride == 1 && holds(y, width, height)) lumaRows(argb, y) else lumaSamples(argb, y)
    val known = holds(u, half, height / 2) && holds(v, half, height / 2)
    when {
      known && u.pixelStride == 1 && v.pixelStride == 1 -> planarRows(argb, u, v)
      known && alternate(u, v) -> alternateRows(argb, u, v, uFirst = true)
      known && alternate(v, u) -> alternateRows(argb, v, u, uFirst = false)
      else -> chromaSamples(argb, u, v)
    }
  }

  /** Whether [plane] has room for every sample, in rows that do not run into each other. */
  private fun holds(plane: YuvPlane, columns: Int, rows: Int): Boolean {
    if (columns < 1 || rows < 1) return false
    val row = (columns - 1) * plane.pixelStride + 1
    return plane.rowStride >= row && (rows - 1) * plane.rowStride + row <= plane.size
  }

  /**
   * Whether [second] is the memory of [first] one byte later, so their samples
   * take turns (NV12 and NV21). Two planes can also have a pixel stride of 2
   * apart from each other, and only a write tells: it is undone right away.
   */
  private fun alternate(first: YuvPlane, second: YuvPlane): Boolean {
    if (first.pixelStride != 2 || second.pixelStride != 2) return false
    // A row of both has to fit before the next one starts.
    if (first.rowStride != second.rowStride || first.rowStride < half * 2 || first.size < 2) return false
    val was = second.get(0)
    if (first.get(1) != was) return false
    first.put(1, (was.toInt() xor 0xff).toByte())
    val shared = second.get(0) != was
    first.put(1, was)
    return shared
  }

  private fun lumaRows(argb: IntArray, y: YuvPlane) {
    // Read once: a field is read again for every sample.
    val line = line
    val width = width
    for (row in 0 until height) {
      val from = row * width
      for (col in 0 until width) line[col] = luma(argb[from + col])
      y.put(row * y.rowStride, line, 0, width)
    }
  }

  private fun planarRows(argb: IntArray, u: YuvPlane, v: YuvPlane) {
    for (row in 0 until height / 2) {
      chromaLine(argb, row, uAt = 0, vAt = half, step = 1)
      u.put(row * u.rowStride, line, 0, half)
      v.put(row * v.rowStride, line, half, half)
    }
  }

  /** The last sample goes in through its own plane: [first] can end right before it. */
  private fun alternateRows(argb: IntArray, first: YuvPlane, second: YuvPlane, uFirst: Boolean) {
    val last = half * 2 - 1
    for (row in 0 until height / 2) {
      chromaLine(argb, row, uAt = if (uFirst) 0 else 1, vAt = if (uFirst) 1 else 0, step = 2)
      val start = row * first.rowStride
      first.put(start, line, 0, last)
      second.put(start + last - 1, line[last])
    }
  }

  private fun chromaLine(argb: IntArray, row: Int, uAt: Int, vAt: Int, step: Int) {
    val line = line
    val top = row * 2 * width
    for (col in 0 until half) chroma(argb, top + col * 2) { u, v ->
      line[uAt + col * step] = u
      line[vAt + col * step] = v
    }
  }

  /** For planes laid out in any other way: one sample at a time. */
  private fun lumaSamples(argb: IntArray, y: YuvPlane) {
    for (row in 0 until height) {
      for (col in 0 until width) y.put(row * y.rowStride + col * y.pixelStride, luma(argb[row * width + col]))
    }
  }

  private fun chromaSamples(argb: IntArray, u: YuvPlane, v: YuvPlane) {
    for (row in 0 until height / 2) {
      for (col in 0 until half) chroma(argb, (row * width + col) * 2) { cb, cr ->
        u.put(row * u.rowStride + col * u.pixelStride, cb)
        v.put(row * v.rowStride + col * v.pixelStride, cr)
      }
    }
  }

  private fun luma(p: Int) = Bt709.y((p shr 16) and 0xff, (p shr 8) and 0xff, p and 0xff).toByte()

  /** The chroma of the 2x2 block whose top left pixel is at [at]. */
  private inline fun chroma(argb: IntArray, at: Int, use: (u: Byte, v: Byte) -> Unit) {
    val a = argb[at]
    val b = argb[at + 1]
    val c = argb[at + width]
    val d = argb[at + width + 1]
    val red = (((a shr 16) and 0xff) + ((b shr 16) and 0xff) + ((c shr 16) and 0xff) + ((d shr 16) and 0xff)) shr 2
    val green = (((a shr 8) and 0xff) + ((b shr 8) and 0xff) + ((c shr 8) and 0xff) + ((d shr 8) and 0xff)) shr 2
    val blue = ((a and 0xff) + (b and 0xff) + (c and 0xff) + (d and 0xff)) shr 2
    use(Bt709.u(red, green, blue).toByte(), Bt709.v(red, green, blue).toByte())
  }
}
