package com.nabrila.core

import android.graphics.Bitmap
import java.io.ByteArrayOutputStream
import java.nio.ByteBuffer

/**
 * Compresses each replay frame to JPEG while the app runs. Not thread-safe:
 * the plugin calls it from the channel's one background task queue.
 */
internal class JpegEncoder {
  /** One bitmap reused for every JPEG of the same size. */
  private var reusable: Bitmap? = null

  /** RGBA pixels → JPEG bytes at [quality] (0 to 100). */
  fun encode(rgba: ByteArray, width: Int, height: Int, quality: Int): ByteArray {
    require(width > 0 && height > 0 && quality in 0..100)
    require(rgba.size.toLong() / 4L / width.toLong() >= height.toLong())
    val needed = width * height * 4
    val bitmap = reusable?.takeIf { !it.isRecycled && it.width == width && it.height == height }
      ?: Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888).also {
        reusable?.recycle()
        reusable = it
      }
    // ARGB_8888 keeps its pixels as R, G, B, A bytes, the order Flutter gives.
    bitmap.copyPixelsFromBuffer(ByteBuffer.wrap(rgba, 0, needed))
    val out = ByteArrayOutputStream(64 * 1024)
    check(bitmap.compress(Bitmap.CompressFormat.JPEG, quality, out)) { "compress" }
    return out.toByteArray()
  }
}
