package com.nabrila.core

/**
 * RGB to limited-range YUV with the BT.709 numbers: what a browser takes for
 * granted in a video the size of a phone, and what the iPhone writes. With
 * the older BT.601 ones greens came out darker in the report than in the app.
 */
internal object Bt709 {
  fun y(r: Int, g: Int, b: Int) = ((47 * r + 157 * g + 16 * b + 128) shr 8) + 16

  fun u(r: Int, g: Int, b: Int) = ((-26 * r - 86 * g + 112 * b + 128) shr 8) + 128

  fun v(r: Int, g: Int, b: Int) = ((112 * r - 102 * g - 10 * b + 128) shr 8) + 128
}
