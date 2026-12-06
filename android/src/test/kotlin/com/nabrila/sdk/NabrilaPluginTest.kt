package com.nabrila.sdk

import io.flutter.plugin.common.EventChannel
import java.io.File
import java.util.Base64
import java.util.concurrent.Executors
import kotlinx.coroutines.asCoroutineDispatcher
import kotlinx.coroutines.runBlocking
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class NabrilaPluginTest {
  @Test
  fun videoThrowsFlutterErrorWhenDetached() = runBlocking {
    val plugin = NabrilaPlugin()
    try {
      plugin.video(emptyList(), emptyList(), 320, 480, 500_000, 0.5)
      fail("Expected FlutterError when detached")
    } catch (e: FlutterError) {
      assertEquals("video_failed", e.code)
    }
  }

  @Test
  fun videoWrapsShutdownRaceIntoFlutterError() = runBlocking {
    val plugin = NabrilaPlugin()
    val worker = Executors.newSingleThreadExecutor()
    val dispatcher = worker.asCoroutineDispatcher()
    plugin.videoDispatcher = dispatcher
    // Simulate onDetachedFromEngine shutting down the executor between reading
    // videoDispatcher and withContext(dispatcher) dispatching work.
    worker.shutdownNow()

    try {
      plugin.video(emptyList(), emptyList(), 320, 480, 500_000, 0.5)
      fail("Expected FlutterError when videoWorker is shut down")
    } catch (e: FlutterError) {
      assertEquals("video_failed", e.code)
    }
  }

  @Test
  fun jpegRejectsInt32OverflowDimensionsAsFlutterError() = runBlocking {
    val plugin = NabrilaPlugin()
    // 65536 * 65536 * 4 overflows 32-bit Int to 0; JpegEncoder must reject it
    // via Long arithmetic before touching Bitmap.createBitmap.
    try {
      plugin.jpeg(ByteArray(0), 65536L, 65536L, 80L)
      fail("Expected FlutterError on overflowing dimensions")
    } catch (e: FlutterError) {
      assertEquals("jpeg_failed", e.code)
    }
  }

  @Test
  fun jpegRejectsLongDimensionsAboveIntMaxBeforeTruncation() = runBlocking {
    val plugin = NabrilaPlugin()
    // (1L shl 32) + 1L silently truncates to 1 via toInt(), bypassing JpegEncoder's size check.
    val overflowingWidth = (1L shl 32) + 1L
    try {
      plugin.jpeg(ByteArray(4), overflowingWidth, 1L, 80L)
      fail("Expected FlutterError on Long width > Int.MAX_VALUE")
    } catch (e: FlutterError) {
      assertEquals("jpeg_failed", e.code)
      assertTrue(
        "Expected IllegalArgumentException, got: ${e.message}",
        e.message?.contains("IllegalArgumentException") == true,
      )
    }
  }

  @Test
  fun sealGivesTheExactEnvelopeOfEveryVectorWithAPayload() = runBlocking {
    val plugin = NabrilaPlugin()
    val vectors = loadVectors()
    val withPayload = (0 until vectors.length()).map { vectors.getJSONObject(it) }.filter { it.has("payloadB64") }
    assertTrue(withPayload.isNotEmpty())
    for (v in withPayload) {
      val sealed = plugin.seal(
        Base64.getDecoder().decode(v.getString("payloadB64")),
        Base64.getUrlDecoder().decode(v.getString("keyB64url")),
        Base64.getUrlDecoder().decode(v.getString("ivB64url")),
        v.getLong("flags"),
      )
      assertArrayEquals(v.getString("name"), Base64.getDecoder().decode(v.getString("envelopeB64")), sealed)
    }
  }

  @Test
  fun sealReportsAnEnvelopeOverTheCapWithItsSize() = runBlocking {
    val plugin = NabrilaPlugin()
    val room = 2097152 - 18 - 16
    try {
      plugin.seal(ByteArray(room + 1), ByteArray(32), ByteArray(12), 0L)
      fail("Expected FlutterError over the cap")
    } catch (e: FlutterError) {
      assertEquals("envelope_too_large", e.code)
      assertEquals(2097152L + 1, e.details)
    }
  }

  @Test
  fun sealRejectsBadArgumentsWithTheirOwnCode() = runBlocking {
    val plugin = NabrilaPlugin()
    val bad = listOf<suspend () -> Unit>(
      { plugin.seal(ByteArray(1), ByteArray(31), ByteArray(12), 0L) },
      { plugin.seal(ByteArray(1), ByteArray(32), ByteArray(11), 0L) },
      { plugin.seal(ByteArray(1), ByteArray(32), ByteArray(12), 256L) },
      { plugin.seal(ByteArray(1), ByteArray(32), ByteArray(12), (1L shl 32) + 1L) },
    )
    for (call in bad) {
      try {
        call()
        fail("Expected FlutterError on bad arguments")
      } catch (e: FlutterError) {
        assertEquals("seal_args", e.code)
      }
    }
  }

  @Test
  fun shakeStreamStopsPriorDetectorOnDoubleListenAndOnDetachStop() {
    val handles = mutableListOf<FakeShakeHandle>()
    val stream = ShakeStream { onShake ->
      FakeShakeHandle(onShake = onShake).also { handles += it }
    }
    val sink1 = RecordingSink()
    val sink2 = RecordingSink()

    stream.onListen(null, sink1)
    assertEquals(1, handles.size)
    assertEquals(1, handles[0].starts)
    assertEquals(0, handles[0].stops)

    // Second onListen without onCancel must stop the first detector (no sensor leak).
    stream.onListen(null, sink2)
    assertEquals(2, handles.size)
    assertEquals(1, handles[0].stops)
    assertEquals(1, handles[1].starts)
    assertEquals(0, handles[1].stops)

    // Triggering the active detector forwards to the latest sink.
    handles[1].onShake()
    assertEquals(0, sink1.successCount)
    assertEquals(1, sink2.successCount)

    // Direct stop() (called from onDetachedFromEngine) stops active detector.
    stream.stop()
    assertEquals(1, handles[1].stops)
    // Repeating stop() is idempotent.
    stream.stop()
    assertEquals(1, handles[1].stops)
  }

  @Test
  fun shakeStreamEndsSinkWhenSensorUnavailable() {
    var created: FakeShakeHandle? = null
    val stream = ShakeStream { onShake ->
      FakeShakeHandle(canStart = false, onShake = onShake).also { created = it }
    }
    val sink = RecordingSink()

    stream.onListen(null, sink)
    assertTrue(sink.ended)
    assertEquals(1, created!!.starts)
    // Detach stop does not call stop() on an unstarted handle.
    stream.stop()
    assertEquals(0, created.stops)
  }

  private class FakeShakeHandle(
    private val canStart: Boolean = true,
    val onShake: () -> Unit,
  ) : ShakeHandle {
    var starts = 0
    var stops = 0

    override fun start(): Boolean {
      starts++
      return canStart
    }

    override fun stop() {
      stops++
    }
  }

  private class RecordingSink : EventChannel.EventSink {
    var successCount = 0
    var ended = false

    override fun success(event: Any?) {
      successCount++
    }

    override fun error(errorCode: String?, errorMessage: String?, errorDetails: Any?) {}

    override fun endOfStream() {
      ended = true
    }
  }
}

/** Finds the shared vectors file from the module folder up. */
private fun loadVectors() = JSONObject(findVectors().readText()).getJSONArray("vectors")

private fun findVectors(): File {
  System.getProperty("nabrila.vectors")?.let { return File(it) }
  var dir: File? = File(checkNotNull(System.getProperty("user.dir"))).absoluteFile
  repeat(6) {
    dir?.let { d -> File(d, "test/vectors/vectors.json").takeIf { it.isFile }?.let { return it } }
    dir = dir?.parentFile
  }
  error("vectors.json not found; set -Dnabrila.vectors")
}
