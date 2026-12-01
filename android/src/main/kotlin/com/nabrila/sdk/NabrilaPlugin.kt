package com.nabrila.sdk

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.PersistableBundle
import io.flutter.embedding.engine.plugins.FlutterPlugin
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import io.flutter.plugin.common.StandardMethodCodec
import java.io.File
import java.util.Locale
import java.util.concurrent.Executors

/**
 * Native side of the SDK: the `nabrila/native` channel (replay encoding,
 * outbox folder, device model, sensitive copy) and the `nabrila/shake`
 * stream. It only decodes arguments and hands the work to [JpegEncoder],
 * [VideoEncoder] and [ShakeDetector]; the SDK's logic lives in Dart.
 *
 * Nothing runs on the main thread: the channel decodes its arguments on a
 * background task queue (on recent Flutter versions the main thread is also
 * the UI thread), JPEGs are made there, and videos on their own thread so a
 * long video never delays the next frame.
 */
class NabrilaPlugin : FlutterPlugin, MethodChannel.MethodCallHandler {
  private var channel: MethodChannel? = null
  private var shake: EventChannel? = null
  private lateinit var context: Context
  private lateinit var outboxDir: File
  private lateinit var video: VideoEncoder
  private val jpeg = JpegEncoder()
  private val videoWorker = Executors.newSingleThreadExecutor()
  private val main = Handler(Looper.getMainLooper())

  override fun onAttachedToEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    context = binding.applicationContext
    video = VideoEncoder(context.cacheDir)
    videoWorker.execute { video.deleteLeftovers() }
    // Kept out of backups and device transfers: reports wait here only
    // until the server confirms them.
    outboxDir = File(context.noBackupFilesDir, "nabrila-outbox")
    val messenger = binding.binaryMessenger
    channel = MethodChannel(
      messenger, "nabrila/native", StandardMethodCodec.INSTANCE, messenger.makeBackgroundTaskQueue(),
    ).also { it.setMethodCallHandler(this) }
    shake = EventChannel(messenger, "nabrila/shake").also {
      it.setStreamHandler(ShakeDetector(context))
    }
  }

  override fun onDetachedFromEngine(binding: FlutterPlugin.FlutterPluginBinding) {
    channel?.setMethodCallHandler(null)
    channel = null
    shake?.setStreamHandler(null)
    shake = null
  }

  override fun onMethodCall(call: MethodCall, result: MethodChannel.Result) {
    when (call.method) {
      "supported" -> main.post { result.success(Build.VERSION.SDK_INT >= VideoEncoder.MIN_SDK) }
      // iOS needs time granted to finish an upload in the background;
      // Android keeps a backgrounded app running.
      "beginBackground", "endBackground" -> main.post { result.success(null) }
      // Matched by the remote replay switch, e.g. "samsung sm-a155f".
      "deviceModel" -> main.post {
        result.success("${Build.MANUFACTURER} ${Build.MODEL}".lowercase(Locale.ROOT))
      }
      "storageDir" -> {
        val path = try { outboxDir.apply { mkdirs() }.absolutePath } catch (e: Throwable) { null }
        main.post { result.success(path) }
      }
      // A link with the report key: Android 13+ keeps it out of the
      // clipboard preview and the keyboard's suggestions.
      "copySensitive" -> main.post { result.success(copySensitive(call.argument<String>("text"))) }
      // `{rgba, width, height, quality}` → JPEG bytes.
      "jpeg" -> respond(call, result) {
        jpeg.encode(
          rgba = call.argument<ByteArray>("rgba")!!,
          width = call.argument<Int>("width")!!,
          height = call.argument<Int>("height")!!,
          quality = call.argument<Int>("quality")!!,
        )
      }
      // `{frames, times, width, height, bitrate, quality}` → MP4 bytes.
      "video" -> videoWorker.execute {
        respond(call, result) {
          video.encode(
            frames = call.argument<List<ByteArray>>("frames")!!,
            times = call.argument<List<Number>>("times")!!.map { it.toLong() },
            width = call.argument<Int>("width")!!,
            height = call.argument<Int>("height")!!,
            bitrate = call.argument<Int>("bitrate")!!,
            quality = call.argument<Double>("quality")!!,
          )
        }
      }
      else -> main.post { result.notImplemented() }
    }
  }

  private fun copySensitive(text: String?): Boolean {
    if (text == null) return false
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

  private fun respond(call: MethodCall, result: MethodChannel.Result, work: () -> ByteArray) {
    try {
      val bytes = work()
      main.post { result.success(bytes) }
    } catch (e: Throwable) {
      // OutOfMemoryError and missing arguments included: the report goes
      // out without the replay.
      main.post { result.error("${call.method}_failed", e.toString(), null) }
    }
  }
}
