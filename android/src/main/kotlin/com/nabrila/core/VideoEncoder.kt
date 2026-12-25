package com.nabrila.core

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.media.MediaCodec
import android.media.MediaCodecInfo
import android.media.MediaCodecList
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.media.MediaMuxer
import android.os.Build
import java.io.File
import java.nio.ByteBuffer
import java.util.Locale
import java.util.UUID
import kotlin.math.roundToInt

/**
 * Turns the kept replay frames into one H.264 video when a report is sent.
 *
 * Defenses against known device bugs: no Exynos C2 encoder (broken
 * videos), bitrate clamped to the encoder's range, timestamps forced to
 * increase, no muxer stop without samples, bounded wait for the end of the
 * stream. Frames go in as YUV buffers with their real times instead of being
 * drawn on an input surface: no canvas (whose hardware path crashes natively
 * on some Xiaomi, Motorola and Unisoc phones and on the emulator) and a rate
 * control that knows the time between frames.
 *
 * Replay needs Android 8 ([MIN_SDK]); below it `supported` says no and
 * reports carry the screenshot only. It is not thread-safe: the plugin calls
 * it from one worker thread.
 */
internal class VideoEncoder(private val cacheDir: File) {
  /** Deletes the videos a process killed mid-encode left behind. */
  fun deleteLeftovers() {
    cacheDir.listFiles { f ->
      f.name.startsWith("nabrila-") && f.name.endsWith(".mp4") && !f.name.startsWith(processPrefix)
    }
      ?.forEach { it.delete() }
  }

  /**
   * [frames] (JPEGs) at [times] (ms from the first frame) → MP4 bytes, one
   * H.264 sample per frame at its time. [quality] goes from 0 to 1.
   * Tries the hardware encoder first and the software one if it refuses.
   */
  fun encode(
    frames: List<ByteArray>,
    times: List<Long>,
    width: Int,
    height: Int,
    bitrate: Int,
    quality: Double,
  ): ByteArray {
    require(frames.isNotEmpty() && frames.size == times.size && width > 0 && height > 0)
    val clampedQuality = if (quality.isFinite()) quality.coerceIn(0.0, 1.0) else 0.5
    val errors = mutableListOf<String>()
    for (name in avcEncoders()) {
      try {
        return encodeWith(name, frames, times, width, height, bitrate, clampedQuality)
      } catch (e: Throwable) {
        if (e is OutOfMemoryError) throw e
        // A video that does not match its frames lands here too: Google's
        // software encoder on the Android 9 and 11 emulators writes black or
        // green pictures without any error.
        errors += "$name: $e"
      }
    }
    throw IllegalStateException(if (errors.isEmpty()) "no usable H.264 encoder" else errors.joinToString("; "))
  }

  private fun encodeWith(
    name: String,
    frames: List<ByteArray>,
    times: List<Long>,
    sourceWidth: Int,
    sourceHeight: Int,
    bitrate: Int,
    quality: Double,
  ): ByteArray {
    val codec = MediaCodec.createByCodecName(name)
    var muxer: MediaMuxer? = null
    var bitmap: Bitmap? = null
    val file = File(cacheDir, "${processPrefix}${UUID.randomUUID()}.mp4")
    try {
      val type = codec.codecInfo.getCapabilitiesForType(MediaFormat.MIMETYPE_VIDEO_AVC)
      check(type.colorFormats.contains(YUV420_FLEXIBLE)) { "no flexible YUV input" }
      // Declared nullable from API 37's stubs on; an AVC encoder always has both.
      val video = checkNotNull(type.videoCapabilities) { "no video capabilities" }
      val encoder = checkNotNull(type.encoderCapabilities) { "no encoder capabilities" }
      val picture = fit(video, sourceWidth, sourceHeight)
      val (width, height) = picture.codedWidth to picture.codedHeight
      val format = MediaFormat.createVideoFormat(MediaFormat.MIMETYPE_VIDEO_AVC, width, height).apply {
        setInteger(MediaFormat.KEY_COLOR_FORMAT, YUV420_FLEXIBLE)
        setInteger(MediaFormat.KEY_FRAME_RATE, 1)
        setInteger(MediaFormat.KEY_I_FRAME_INTERVAL, 30)
        setInteger(MediaFormat.KEY_BIT_RATE, video.bitrateRange.clamp(bitrate))
        // The colors [writeYuv] writes, named: a player that has to guess
        // shows others.
        nameColors(this)
        // B-frames would reorder samples, even in a short burst.
        if (Build.VERSION.SDK_INT >= 29) setInteger(MediaFormat.KEY_MAX_B_FRAMES, 0)
        // Software encoders (and some cheap hardware ones) overshoot the
        // bitrate on busy frames; a floor on the quantizer keeps them close.
        if (Build.VERSION.SDK_INT >= 31) {
          setInteger(MediaFormat.KEY_VIDEO_QP_MIN, MIN_QP)
          setInteger(MediaFormat.KEY_VIDEO_QP_MAX, 51)
        }
        // Constant quality where the encoder has it (qualityRange is API 28+).
        // Not on Google's software encoders: they are the last resort, and
        // the plain bitrate is the mode they handle best.
        if (Build.VERSION.SDK_INT >= 28 && !isSoftware(name) &&
          encoder.isBitrateModeSupported(MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CQ)
        ) {
          val range = encoder.qualityRange
          setInteger(MediaFormat.KEY_BITRATE_MODE, MediaCodecInfo.EncoderCapabilities.BITRATE_MODE_CQ)
          setInteger(MediaFormat.KEY_QUALITY, range.lower + ((range.upper - range.lower) * quality).toInt())
        }
      }
      codec.configure(format, null, null, MediaCodec.CONFIGURE_FLAG_ENCODE)
      codec.start()
      muxer = MediaMuxer(file.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
      val drain = Drain(codec, muxer, picture)
      val pixels = IntArray(width * height)
      val options = BitmapFactory.Options().apply { inMutable = true }
      // Puts a frame in [pixels]; false leaves there the one it had.
      fun load(jpeg: ByteArray): Boolean {
        val decoded = decode(jpeg, options, bitmap) ?: return false
        bitmap = decoded
        // Frames come at the governor's different scales. One of the size of
        // the video, nearly all of them, goes in as it is.
        val same = decoded.width == picture.width && decoded.height == picture.height
        val sized = if (same) decoded else Bitmap.createScaledBitmap(decoded, picture.width, picture.height, true)
        try {
          sized.getPixels(pixels, 0, width, 0, 0, picture.width, picture.height)
        } finally {
          if (sized !== decoded) sized.recycle()
        }
        picture.fill(pixels)
        return true
      }
      var loaded = false
      var previous = -1L
      var queued = 0
      var first: Luma? = null
      var firstUs = 0L
      var last: Luma? = null
      for ((index, jpeg) in frames.withIndex()) {
        val ms = times[index]
        if (ms <= previous) continue
        // The report counts on a picture at each of these times. One that
        // cannot be read shows the one before it or, while none came yet, the
        // next one.
        loaded = load(jpeg) || loaded || frames.drop(index + 1).any(::load)
        check(loaded) { "no frame can be read" }
        val input = drain.inputBuffer()
        val image = codec.getInputImage(input) ?: error("no input image")
        writeYuv(image, pixels, width, height)
        if (first == null) {
          first = Luma.of(pixels, width, height)
          firstUs = ms * 1000
        } else if (index == frames.lastIndex) {
          last = Luma.of(pixels, width, height)
        }
        // The real time goes to the encoder, so its rate control knows a
        // second passes between pictures even though they arrive at once.
        codec.queueInputBuffer(input, 0, width * height * 3 / 2, ms * 1000, 0)
        queued++
        previous = ms
        drain.run(endOfStream = false)
      }
      codec.queueInputBuffer(drain.inputBuffer(), 0, 0, (previous + 1) * 1000, MediaCodec.BUFFER_FLAG_END_OF_STREAM)
      drain.run(endOfStream = true)
      checkSampleCount(queued, drain.samples)
      muxer.stop()
      // Some encoders take every frame and still write a black or garbled
      // video without any error. Compare the first and last pictures with their
      // input. A mismatch tries the next encoder.
      first?.let { verify(file, firstUs, it) }
      last?.let { verify(file, previous * 1000, it) }
      return file.readBytes()
    } finally {
      // Each step on its own, so one failure still frees the rest.
      try { codec.stop() } catch (_: Throwable) {}
      try { codec.release() } catch (_: Throwable) {}
      try { muxer?.release() } catch (_: Throwable) {}
      bitmap?.recycle()
      file.delete()
    }
  }

  /**
   * Decodes [jpeg] into the memory of [reuse] when it fits. A frame bigger
   * than that bitmap makes the decoder throw: it is decoded again without it.
   */
  private fun decode(jpeg: ByteArray, options: BitmapFactory.Options, reuse: Bitmap?): Bitmap? {
    options.inBitmap = reuse
    return try {
      BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, options)
    } catch (_: IllegalArgumentException) {
      options.inBitmap = null
      BitmapFactory.decodeByteArray(jpeg, 0, jpeg.size, options)
    }
  }

  /** Throws if the picture at [atUs] does not look like [expected]. */
  private fun verify(file: File, atUs: Long, expected: Luma) {
    val retriever = MediaMetadataRetriever()
    var frame: Bitmap? = null
    try {
      retriever.setDataSource(file.path)
      frame = retriever.getFrameAtTime(atUs, MediaMetadataRetriever.OPTION_CLOSEST)
        ?: error("video unreadable")
      val pixels = IntArray(frame.width * frame.height)
      frame.getPixels(pixels, 0, frame.width, 0, 0, frame.width, frame.height)
      val got = Luma.of(pixels, frame.width, frame.height)
      check(expected.matches(got)) { "video does not match its frames ($expected vs $got)" }
    } finally {
      frame?.recycle()
      try { retriever.release() } catch (_: Throwable) {}
    }
  }

  /** Moves encoded samples into the muxer. */
  private class Drain(
    private val codec: MediaCodec,
    private val muxer: MediaMuxer,
    private val picture: VideoFrame,
  ) {
    var samples = 0
    private var started = false
    private var track = -1
    private var lastUs = -1L
    private val info = MediaCodec.BufferInfo()

    /** A free input buffer, draining output while the encoder is full. */
    fun inputBuffer(): Int {
      repeat(300) {
        val index = codec.dequeueInputBuffer(10_000)
        if (index >= 0) return index
        run(endOfStream = false)
      }
      error("encoder stalled")
    }

    fun run(endOfStream: Boolean) {
      // Some hardware encoders never send the end of the stream: give up
      // after about three seconds without output instead of hanging.
      var idle = 0
      while (true) {
        val index = codec.dequeueOutputBuffer(info, if (endOfStream) 10_000 else 0)
        when {
          index == MediaCodec.INFO_TRY_AGAIN_LATER -> {
            if (!endOfStream || ++idle > 300) return
          }
          index == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
            check(!started) { "format changed twice" }
            // Not every encoder repeats the colors it was told: the file does.
            val format = codec.outputFormat.also(::nameColors)
            showOnly(picture, format)
            track = muxer.addTrack(format)
            muxer.start()
            started = true
          }
          index >= 0 -> {
            idle = 0
            val data = codec.getOutputBuffer(index)
            val config = (info.flags and MediaCodec.BUFFER_FLAG_CODEC_CONFIG) != 0
            if (data != null && !config && info.size > 0 && started) {
              // The muxer rejects times that do not increase.
              info.presentationTimeUs = maxOf(info.presentationTimeUs, lastUs + 1)
              lastUs = info.presentationTimeUs
              data.position(info.offset)
              data.limit(info.offset + info.size)
              muxer.writeSampleData(track, data, info)
              samples++
            }
            codec.releaseOutputBuffer(index, false)
            if ((info.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0) return
          }
        }
      }
    }
  }

  companion object {
    internal val processPrefix = "nabrila-${UUID.randomUUID()}-"

    internal fun checkSampleCount(queued: Int, samples: Int) {
      check(queued > 0 && samples == queued) { "encoded $samples of $queued frames" }
    }


    /** Android 8: older phones are under 1% of use and their encoders crash. */
    const val MIN_SDK = 26

    /** Lowest quantizer allowed (0 is lossless, 51 the coarsest). */
    private const val MIN_QP = 32

    /** Where an H.264 encoder leaves the header of the video. */
    private const val SPS_KEY = "csd-0"

    private const val YUV420_FLEXIBLE = MediaCodecInfo.CodecCapabilities.COLOR_FormatYUV420Flexible

    /** What [writeYuv] writes, in the words of the file. */
    fun nameColors(format: MediaFormat) {
      format.setInteger(MediaFormat.KEY_COLOR_STANDARD, MediaFormat.COLOR_STANDARD_BT709)
      format.setInteger(MediaFormat.KEY_COLOR_TRANSFER, MediaFormat.COLOR_TRANSFER_SDR_VIDEO)
      format.setInteger(MediaFormat.KEY_COLOR_RANGE, MediaFormat.COLOR_RANGE_LIMITED)
    }

    /**
     * RGB to limited-range YUV 4:2:0 into the encoder's own planes, honoring
     * their strides (each vendor lays them out differently). Chroma is the
     * average of each 2x2 block, so thin colored text stays clean.
     */
    fun writeYuv(image: android.media.Image, argb: IntArray, width: Int, height: Int) {
      val planes = image.planes
      val y = planes[0]
      val yBuf = y.buffer
      for (row in 0 until height) {
        val base = row * y.rowStride
        for (col in 0 until width) {
          val p = argb[row * width + col]
          yBuf.put(base + col * y.pixelStride, Bt709.y((p shr 16) and 0xff, (p shr 8) and 0xff, p and 0xff).toByte())
        }
      }
      val u = planes[1]
      val v = planes[2]
      val uBuf = u.buffer
      val vBuf = v.buffer
      for (row in 0 until height / 2) {
        for (col in 0 until width / 2) {
          var r = 0
          var g = 0
          var b = 0
          for (dy in 0..1) for (dx in 0..1) {
            val p = argb[(row * 2 + dy) * width + col * 2 + dx]
            r += (p shr 16) and 0xff
            g += (p shr 8) and 0xff
            b += p and 0xff
          }
          r = r shr 2
          g = g shr 2
          b = b shr 2
          uBuf.put(row * u.rowStride + col * u.pixelStride, Bt709.u(r, g, b).toByte())
          vBuf.put(row * v.rowStride + col * v.pixelStride, Bt709.v(r, g, b).toByte())
        }
      }
    }

    fun isSoftware(name: String) = name.startsWith("OMX.google.") || name.startsWith("c2.android.")

    /** H.264 encoders to try in order: hardware first, then software. */
    fun avcEncoders(): List<String> {
      val all = MediaCodecList(MediaCodecList.REGULAR_CODECS).codecInfos.filter { info ->
        info.isEncoder && info.supportedTypes.any { it.equals(MediaFormat.MIMETYPE_VIDEO_AVC, true) }
      }.map { it.name }
      // The Exynos C2 encoder produces broken videos (Pixel and Samsung).
      val hardware = all.filter { !isSoftware(it) && !it.lowercase(Locale.ROOT).startsWith("c2.exynos") }
      // Google's software encoder is the last resort. On Android 7 it
      // crashes the system media process, which is why replay starts at
      // Android 8. Where it writes a broken video, the check after encoding
      // catches it and the report carries the frames.
      val software = all.filter(::isSoftware)
      return (hardware.take(2) + software).distinct()
    }

    /** The picture as it is or, for an encoder that takes nothing so big, smaller in the same shape. */
    fun fit(caps: MediaCodecInfo.VideoCapabilities, width: Int, height: Int): VideoFrame {
      var scale = 1.0
      repeat(20) {
        val frame = VideoFrame(
          maxOf(1, (width * scale).roundToInt()),
          maxOf(1, (height * scale).roundToInt()),
        )
        if (caps.isSizeSupported(frame.codedWidth, frame.codedHeight)) return frame
        scale *= 0.9
      }
      throw IllegalArgumentException("size ${width}x$height not supported")
    }

    /** Says in the file which part of the coded blocks is the picture. */
    fun showOnly(picture: VideoFrame, format: MediaFormat) {
      val header = format.getByteBuffer(SPS_KEY) ?: return
      val bytes = ByteArray(header.remaining()).also { header.duplicate().get(it) }
      val cut = SpsCrop.write(
        bytes,
        right = picture.codedWidth - picture.shownWidth,
        bottom = picture.codedHeight - picture.shownHeight,
      ) ?: return
      format.setByteBuffer(SPS_KEY, ByteBuffer.wrap(cut))
      format.setInteger(MediaFormat.KEY_WIDTH, picture.shownWidth)
      format.setInteger(MediaFormat.KEY_HEIGHT, picture.shownHeight)
    }
  }
}
