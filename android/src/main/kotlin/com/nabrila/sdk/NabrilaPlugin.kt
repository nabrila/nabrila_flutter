package com.nabrila.sdk

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.PersistableBundle
import com.nabrila.core.DeviceSignals
import com.nabrila.core.EnvelopeSealer
import com.nabrila.core.EnvelopeTooLargeException
import com.nabrila.core.JpegEncoder
import com.nabrila.core.OutboxFiles
import com.nabrila.core.PhoneClass
import com.nabrila.core.ProcessUsage
import com.nabrila.core.ScreenshotJpeg
import com.nabrila.core.ShakeDetector
import com.nabrila.core.SystemVersion
import com.nabrila.core.VideoEncoder
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.EventChannel
import java.util.Locale
import java.util.concurrent.ExecutorService
import java.util.concurrent.Executors
import kotlinx.coroutines.CoroutineDispatcher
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
 * Nothing heavy runs on the main thread: `jpeg` and `seal` are made on the channel's
 * background task queue, and videos on their own thread so a long video
 * never delays the next frame.
 */
class NabrilaPlugin : FlutterPlugin, NabrilaNativeApi {
  private var messenger: BinaryMessenger? = null
  private var shake: EventChannel? = null
  private var shakeStream: ShakeStream? = null
  private lateinit var context: Context
  private lateinit var outbox: OutboxFiles
  private lateinit var deviceSignals: DeviceSignals
  private lateinit var video: VideoEncoder
  private val jpeg = JpegEncoder()
  private var videoWorker: ExecutorService? = null
  @Volatile internal var videoDispatcher: CoroutineDispatcher? = null

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    shakeStream?.stop()
    videoWorker?.shutdownNow()
    context = binding.applicationContext
    deviceSignals = DeviceSignals(context)
    video = VideoEncoder(context.cacheDir)
    val worker = Executors.newSingleThreadExecutor { r ->
      Thread(r, "nabrila-video").apply { isDaemon = true }
    }
    videoWorker = worker
    videoDispatcher = worker.asCoroutineDispatcher()
    worker.execute { video.deleteLeftovers() }
    // Kept out of backups and device transfers: reports wait here only
    // until the server confirms them.
    outbox = OutboxFiles.inside(context)
    messenger = binding.binaryMessenger.also { NabrilaNativeApi.setUp(it, this) }
    val stream = ShakeStream(context)
    shakeStream = stream
    shake = EventChannel(binding.binaryMessenger, "nabrila/shake").also {
      it.setStreamHandler(stream)
    }
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    messenger?.let { NabrilaNativeApi.setUp(it, null) }
    messenger = null
    shake?.setStreamHandler(null)
    shake = null
    shakeStream?.stop()
    shakeStream = null
    videoDispatcher = null
    videoWorker?.shutdownNow()
    videoWorker = null
  }

  override fun supported(): Boolean = Build.VERSION.SDK_INT >= VideoEncoder.MIN_SDK

  override suspend fun jpeg(rgba: ByteArray, width: Long, height: Long, quality: Long): ByteArray =
    attempt("jpeg") {
      require(width in 1L..Int.MAX_VALUE && height in 1L..Int.MAX_VALUE && quality in 0L..100L)
      jpeg.encode(rgba, width.toInt(), height.toInt(), quality.toInt())
    }

  override fun screenshotJpegMayPay(pngBytes: Long): Boolean = ScreenshotJpeg.mayPay(pngBytes.toInt())

  override suspend fun screenshotJpeg(rgba: ByteArray, width: Long, height: Long, pngBytes: Long): ByteArray? =
    ScreenshotJpeg.insteadOf(pngBytes.toInt(), rgba, width.toInt(), height.toInt())

  // AES-256-GCM through the phone's crypto provider, on the channel's
  // background task queue. Over 2 MB the code says so and the details carry
  // the size; bad arguments and any other failure get their own codes, and
  // the Dart side then seals the report itself.
  override suspend fun seal(plain: ByteArray, key: ByteArray, iv: ByteArray, flags: Long): ByteArray =
    try {
      require(flags in 0L..255L) { "flags must fit one byte" }
      EnvelopeSealer.seal(plain, key, iv, flags.toInt())
    } catch (e: EnvelopeTooLargeException) {
      throw FlutterError("envelope_too_large", e.message, e.bytes.toLong())
    } catch (e: IllegalArgumentException) {
      throw FlutterError("seal_args", e.toString(), null)
    } catch (e: Throwable) {
      throw FlutterError("seal_failed", e.toString(), null)
    }

  override suspend fun video(
    frames: List<ByteArray>,
    times: List<Long>,
    width: Long,
    height: Long,
    bitrate: Long,
    quality: Double,
  ): ByteArray = attempt("video") {
    require(width in 1L..Int.MAX_VALUE && height in 1L..Int.MAX_VALUE && bitrate in 0L..Int.MAX_VALUE)
    val dispatcher = videoDispatcher ?: error("plugin detached")
    withContext(dispatcher) {
      video.encode(frames, times, width.toInt(), height.toInt(), bitrate.toInt(), quality)
    }
  }

  override suspend fun storageDir(): String? = withContext(Dispatchers.IO) {
    try { outbox.dir.apply { mkdirs() }.absolutePath } catch (e: Throwable) { null }
  }

  // Matched by the remote replay switch, e.g. "samsung sm-a155f".
  override fun deviceModel(): String = "${Build.MANUFACTURER} ${Build.MODEL}".lowercase(Locale.ROOT)

  override fun systemVersion(): String? = SystemVersion.read()

  override suspend fun phoneClass(): NativePhoneClass = withContext(Dispatchers.IO) {
    when (PhoneClass.read(context)) {
      PhoneClass.LOW -> NativePhoneClass.LOW
      PhoneClass.NORMAL -> NativePhoneClass.NORMAL
      PhoneClass.HIGH -> NativePhoneClass.HIGH
    }
  }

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

  override suspend fun usage(): NativeUsage = withContext(Dispatchers.IO) {
    val read = ProcessUsage.read()
    NativeUsage(cpuMicros = read.cpuMicros, memoryBytes = read.memoryBytes, ageMicros = read.ageMicros)
  }

  // A link with the report key: Android 13+ keeps it out of the clipboard
  // preview and the keyboard's suggestions.
  override suspend fun copySensitive(text: String): Boolean {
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

  // iOS needs time granted to finish an upload in the background; Android
  // keeps a backgrounded app running.
  override suspend fun beginBackground(): Long? = null

  override fun endBackground(task: Long) {}

  override suspend fun debugShake(): Boolean = false

}

internal interface ShakeHandle {
  fun start(): Boolean
  fun stop()
}

/** Adapts the plain-callback [ShakeDetector] to the `nabrila/shake` event channel. */
internal class ShakeStream(
  private val makeDetector: (onShake: () -> Unit) -> ShakeHandle,
) : EventChannel.StreamHandler {
  constructor(context: Context) : this({ onShake ->
    val made = ShakeDetector(context, onShake)
    object : ShakeHandle {
      override fun start(): Boolean = made.start()
      override fun stop() = made.stop()
    }
  })

  private var detector: ShakeHandle? = null

  override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
    stop()
    val made = makeDetector { events.success(null) }
    if (!made.start()) {
      events.endOfStream()
      return
    }
    detector = made
  }

  override fun onCancel(arguments: Any?) {
    stop()
  }

  fun stop() {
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
