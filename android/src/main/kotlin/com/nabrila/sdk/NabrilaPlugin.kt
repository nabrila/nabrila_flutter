package com.nabrila.sdk

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.PersistableBundle
import com.nabrila.core.DeviceSignals
import com.nabrila.core.JpegEncoder
import com.nabrila.core.OutboxFiles
import com.nabrila.core.ShakeDetector
import com.nabrila.core.VideoEncoder
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import java.util.Locale
import java.util.concurrent.Executors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.withContext

/**
 * Native side of the SDK: the typed [NabrilaNativeApi] of
 * `pigeons/native_api.dart` (replay encoding, outbox folder, device model,
 * sensitive copy) and the `nabrila/shake` stream. It only hands the work to
 * [JpegEncoder], [VideoEncoder] and [ShakeDetector]; the SDK's logic lives
 * in Dart.
 *
 * Nothing heavy runs on the main thread: `jpeg` is made on the channel's
 * background task queue, and videos on their own thread so a long video
 * never delays the next frame.
 */
class NabrilaPlugin : FlutterPlugin, NabrilaNativeApi {
  private var messenger: BinaryMessenger? = null
  private var shake: EventChannel? = null
  private lateinit var context: Context
  private lateinit var outbox: OutboxFiles
  private lateinit var deviceSignals: DeviceSignals
  private lateinit var video: VideoEncoder
  private val jpeg = JpegEncoder()
  private val videoWorker = Executors.newSingleThreadExecutor()
  private val videoDispatcher = videoWorker.asCoroutineDispatcher()

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    context = binding.applicationContext
    deviceSignals = DeviceSignals(context)
    video = VideoEncoder(context.cacheDir)
    videoWorker.execute { video.deleteLeftovers() }
    // Kept out of backups and device transfers: reports wait here only
    // until the server confirms them.
    outbox = OutboxFiles.inside(context)
    messenger = binding.binaryMessenger.also { NabrilaNativeApi.setUp(it, this) }
    shake = EventChannel(binding.binaryMessenger, "nabrila/shake").also {
      it.setStreamHandler(ShakeStream(context))
    }
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    messenger?.let { NabrilaNativeApi.setUp(it, null) }
    messenger = null
    shake?.setStreamHandler(null)
    shake = null
  }

  override fun supported(): Boolean = Build.VERSION.SDK_INT >= VideoEncoder.MIN_SDK

  override suspend fun jpeg(rgba: ByteArray, width: Long, height: Long, quality: Long): ByteArray =
    attempt("jpeg") { jpeg.encode(rgba, width.toInt(), height.toInt(), quality.toInt()) }

  override suspend fun video(
    frames: List<ByteArray>,
    times: List<Long>,
    width: Long,
    height: Long,
    bitrate: Long,
    quality: Double,
  ): ByteArray = withContext(videoDispatcher) {
    attempt("video") { video.encode(frames, times, width.toInt(), height.toInt(), bitrate.toInt(), quality) }
  }

  override suspend fun storageDir(): String? = withContext(Dispatchers.IO) {
    try { outbox.dir.apply { mkdirs() }.absolutePath } catch (e: Throwable) { null }
  }

  // Matched by the remote replay switch, e.g. "samsung sm-a155f".
  override fun deviceModel(): String = "${Build.MANUFACTURER} ${Build.MODEL}".lowercase(Locale.ROOT)

  // Battery saver, heat, memory and free disk for the replay's governor;
  // read on a background thread, every read best effort.
  override suspend fun signals(): NativeSignals = withContext(Dispatchers.IO) {
    val read = deviceSignals.read()
    NativeSignals(
      lowMemory = read.lowMemory,
      powerSave = read.powerSave,
      thermal = read.thermal.toLong(),
      freeDiskBytes = read.freeDiskBytes,
    )
  }

  // A link with the report key: Android 13+ keeps it out of the clipboard
  // preview and the keyboard's suggestions.
  override suspend fun copySensitive(text: String): Boolean = copyLink(text)

  // iOS needs time granted to finish an upload in the background; Android
  // keeps a backgrounded app running.
  override suspend fun beginBackground(): Long? = null

  override fun endBackground(task: Long) {}

  override suspend fun debugShake(): Boolean = false

  private fun copyLink(text: String): Boolean {
    return try {
      val clipboard = context.getSystemService(Context.CLIPBOARD_SERVICE) as ClipboardManager
      val clip = ClipData.newPlainText("Nabrila", text)
      // ClipDescription.EXTRA_IS_SENSITIVE (API 33), by name so it builds
      // with any compileSdk; older versions ignore it.
      clip.description.extras = PersistableBundle().apply {
        putBoolean("android.content.extra.IS_SENSITIVE", true)
      }
      clipboard.setPrimaryClip(clip)
      true
    } catch (e: Throwable) {
      false
    }
  }
}

/** Adapts the plain-callback [ShakeDetector] to the `nabrila/shake` event channel. */
private class ShakeStream(private val context: Context) : EventChannel.StreamHandler {
  private var detector: ShakeDetector? = null

  override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
    val made = ShakeDetector(context) { events.success(null) }
    if (!made.start()) {
      events.endOfStream()
      return
    }
    detector = made
  }

  override fun onCancel(arguments: Any?) {
    detector?.stop()
    detector = null
  }
}

// OutOfMemoryError and bad arguments included: the report goes out without
// the replay.
private inline fun <T> attempt(name: String, work: () -> T): T =
  try {
    work()
  } catch (e: Throwable) {
    throw FlutterError("${name}_failed", e.toString(), null)
  }
