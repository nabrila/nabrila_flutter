package com.nabrila.core

/**
 * How a picture of [width] × [height] is laid in the video that carries it. H.264 is coded in
 * blocks of 16 pixels and some encoders take nothing else, so they are given whole blocks: the
 * picture as it is in the top left, and its last column and row repeated over the rest. The file
 * then says which part to show ([SpsCrop]), as every video of 1080 lines does.
 */
internal data class VideoFrame(val width: Int, val height: Int) {
  /** What the encoder is given. */
  val codedWidth = blocks(width)
  val codedHeight = blocks(height)

  /** What a player shows: the picture, with one more line where a side is odd, which H.264 cannot have. */
  val shownWidth = width + width % 2
  val shownHeight = height + height % 2

  /** Repeats the edge of the picture, already in [pixels], over what its last blocks have left. */
  fun fill(pixels: IntArray) {
    for (row in 0 until height) {
      val start = row * codedWidth
      pixels.fill(pixels[start + width - 1], start + width, start + codedWidth)
    }
    val last = (height - 1) * codedWidth
    for (row in height until codedHeight) pixels.copyInto(pixels, row * codedWidth, last, last + codedWidth)
  }

  private companion object {
    fun blocks(side: Int) = (side + 15) / 16 * 16
  }
}
