package com.nabrila.core

import android.graphics.Bitmap
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer

/**
 * When a screenshot travels as a JPEG instead of a PNG, for both SDKs. A screen full of photos weighs
 * a fifth as a JPEG; one of text or flat colors weighs the same or more, and is only sharp as a PNG.
 * `ScreenshotJpeg.swift` has the same numbers: change both.
 *
 * It never fails: null means that the PNG goes, whatever the reason.
 */
internal object ScreenshotJpeg {
  private const val QUALITY = 90

  /** The most a JPEG can weigh next to the PNG of the same pixels. */
  private const val MAX_PERCENT = 60

  /** What it has to save on top of that. */
  private const val MIN_SAVED_BYTES = 100_000

  /** Whether a JPEG could save enough next to a PNG this heavy. Most flat screens end here, for free. */
  fun mayPay(pngBytes: Int): Boolean = pngBytes > MIN_SAVED_BYTES

  fun isClearlyLighter(jpegBytes: Int, pngBytes: Int): Boolean =
    jpegBytes * 100L <= pngBytes.toLong() * MAX_PERCENT && pngBytes - jpegBytes >= MIN_SAVED_BYTES

  /** The JPEG to send instead of a PNG of [pngBytes] made from the same [rgba], or null. */
  fun insteadOf(pngBytes: Int, rgba: ByteArray, width: Int, height: Int): ByteArray? = orNull {
    val needed = width.toLong() * height * 4
    if (!mayPay(pngBytes) || width <= 0 || height <= 0 || rgba.size.toLong() != needed) return null
    val solid = solidPixels(rgba, width, height) ?: return null
    val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
    try {
      // ARGB_8888 keeps its pixels as R, G, B, A bytes.
      bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(solid))
      encode(bitmap, pngBytes)
    } finally {
      bitmap.recycle()
    }
  }

  /** The same for a [bitmap], which it only reads. */
  fun insteadOf(pngBytes: Int, bitmap: Bitmap): ByteArray? = orNull {
    if (!mayPay(pngBytes) || !isOpaque(bitmap)) null else encode(bitmap, pngBytes)
  }

  private fun encode(bitmap: Bitmap, pngBytes: Int): ByteArray? {
    val out = ByteArrayOutputStream(256 * 1024)
    if (!bitmap.compress(Bitmap.CompressFormat.JPEG, QUALITY, out)) return null
    return bareJpeg(out.toByteArray())?.takeIf { isClearlyLighter(it.size, pngBytes) }
  }

  private fun isOpaque(bitmap: Bitmap): Boolean {
    val row = IntArray(bitmap.width)
    for (y in 0 until bitmap.height) {
      bitmap.getPixels(row, 0, row.size, 0, y, row.size, 1)
      if (row.any { it ushr 24 != 0xff }) return false
    }
    return true
  }

  // OutOfMemoryError included.
  private inline fun orNull(work: () -> ByteArray?): ByteArray? =
    try {
      work()
    } catch (_: Throwable) {
      null
    }
}

/**
 * [rgba] without see-through pixels, or null when the app left some inside the picture: a JPEG has no
 * transparency and would show them black. The last column or row is one only because the size of the
 * screen was rounded up to whole pixels: it repeats the one next to it.
 */
internal fun solidPixels(rgba: ByteArray, width: Int, height: Int): ByteArray? {
  var solid = rgba
  for (i in 3 until rgba.size step 4) {
    if (rgba[i] == 0xff.toByte()) continue
    val x = i / 4 % width
    val y = i / 4 / width
    val fromX = minOf(x, width - 2)
    val fromY = minOf(y, height - 2)
    if (fromX < 0 || fromY < 0 || (x == fromX && y == fromY)) return null
    if (solid === rgba) solid = rgba.copyOf()
    rgba.copyInto(solid, i - 3, (fromY * width + fromX) * 4, (fromY * width + fromX) * 4 + 4)
  }
  return solid
}

/**
 * [jpeg] with the picture and nothing else: the system's encoders add EXIF, a color profile (sRGB, what
 * a JPEG without one already is) and notes of their own. Null when it cannot be read, or when it says
 * that its colors are kept in another way, which only one of those notes tells.
 */
internal fun bareJpeg(jpeg: ByteArray): ByteArray? {
  fun at(i: Int) = jpeg[i].toInt() and 0xff
  if (jpeg.size < 4 || at(0) != 0xff || at(1) != 0xd8) return null
  val out = ByteArrayOutputStream(jpeg.size)
  out.write(jpeg, 0, 2)
  var i = 2
  while (i + 4 <= jpeg.size) {
    val marker = at(i + 1)
    if (at(i) != 0xff || marker == 0xee) return null
    if (marker == 0xda) {
      out.write(jpeg, i, jpeg.size - i)
      return out.toByteArray()
    }
    val length = 2 + (at(i + 2) shl 8 or at(i + 3))
    if (length < 4 || i + length > jpeg.size) return null
    if (marker !in 0xe1..0xef && marker != 0xfe) out.write(jpeg, i, length)
    i += length
  }
  return null
}
