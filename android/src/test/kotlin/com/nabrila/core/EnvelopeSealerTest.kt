package com.nabrila.core

import java.io.File
import java.util.Base64
import org.json.JSONObject
import org.junit.Assert.assertArrayEquals
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Assert.fail
import org.junit.Test

class EnvelopeSealerTest {
  private val vectors = Vectors.load()

  private fun vector(name: String): JSONObject =
    (0 until vectors.length()).map { vectors.getJSONObject(it) }.first { it.getString("name") == name }

  private fun sealVector(name: String) {
    val v = vector(name)
    val sealed = EnvelopeSealer.seal(
      plain = Base64.getDecoder().decode(v.getString("payloadB64")),
      key = Base64.getUrlDecoder().decode(v.getString("keyB64url")),
      iv = Base64.getUrlDecoder().decode(v.getString("ivB64url")),
      flags = v.getInt("flags"),
    )
    assertArrayEquals(Base64.getDecoder().decode(v.getString("envelopeB64")), sealed)
  }

  @Test
  fun plainJsonGivesTheExactEnvelope() = sealVector("plain-json")

  @Test
  fun noImageGivesTheExactEnvelope() = sealVector("no-image")

  @Test
  fun emptyPlainGivesTheExactEnvelope() = sealVector("empty-plain")

  @Test
  fun oneBytePlainGivesTheExactEnvelope() = sealVector("one-byte-plain")

  @Test
  fun zeroJsonLengthGivesTheExactEnvelope() = sealVector("zero-json-length")

  @Test
  fun everyVectorWithAPayloadIsCovered() {
    val withPayload = (0 until vectors.length()).map { vectors.getJSONObject(it) }.filter { it.has("payloadB64") }
    assertEquals(
      setOf("plain-json", "no-image", "empty-plain", "one-byte-plain", "zero-json-length"),
      withPayload.map { it.getString("name") }.toSet(),
    )
    for (v in withPayload) sealVector(v.getString("name"))
  }

  @Test
  fun theHeaderIsMagicVersionFlagsAndIv() {
    val iv = ByteArray(12) { (it + 1).toByte() }
    val sealed = EnvelopeSealer.seal(ByteArray(5), ByteArray(32), iv, 1)
    assertEquals(18 + 5 + 16, sealed.size)
    assertArrayEquals(byteArrayOf(0x4e, 0x42, 0x52, 0x31, 1, 1), sealed.copyOfRange(0, 6))
    assertArrayEquals(iv, sealed.copyOfRange(6, 18))
  }

  @Test
  fun theLargestEnvelopeFitsAndOneByteMoreDoesNot() {
    val room = EnvelopeSealer.MAX_ENVELOPE_BYTES - 18 - 16
    assertEquals(EnvelopeSealer.MAX_ENVELOPE_BYTES, EnvelopeSealer.seal(ByteArray(room), ByteArray(32), ByteArray(12), 0).size)
    try {
      EnvelopeSealer.seal(ByteArray(room + 1), ByteArray(32), ByteArray(12), 0)
      fail("expected EnvelopeTooLargeException")
    } catch (e: EnvelopeTooLargeException) {
      assertEquals(EnvelopeSealer.MAX_ENVELOPE_BYTES + 1, e.bytes)
    }
  }

  @Test
  fun theCapIsTheSameAsDart() = assertEquals(2097152, EnvelopeSealer.MAX_ENVELOPE_BYTES)

  @Test
  fun badSizesAreRejected() {
    for (bad in listOf<() -> Unit>(
      { EnvelopeSealer.seal(ByteArray(1), ByteArray(31), ByteArray(12), 0) },
      { EnvelopeSealer.seal(ByteArray(1), ByteArray(32), ByteArray(11), 0) },
      { EnvelopeSealer.seal(ByteArray(1), ByteArray(32), ByteArray(12), 256) },
    )) {
      try {
        bad()
        fail("expected IllegalArgumentException")
      } catch (e: IllegalArgumentException) {
        assertTrue(e.message.orEmpty().isNotEmpty())
      }
    }
  }
}

/** Finds the shared vectors file from the module folder up, where each SDK keeps it. */
private object Vectors {
  fun load() = org.json.JSONObject(find().readText()).getJSONArray("vectors")

  private fun find(): File {
    System.getProperty("nabrila.vectors")?.let { return File(it) }
    val candidates = listOf("test/vectors/vectors.json", "test/fixtures/vectors.json")
    var dir: File? = File(checkNotNull(System.getProperty("user.dir"))).absoluteFile
    repeat(6) {
      dir?.let { d -> candidates.map { File(d, it) }.firstOrNull { it.isFile }?.let { return it } }
      dir = dir?.parentFile
    }
    error("vectors.json not found; set -Dnabrila.vectors")
  }
}
