package com.nabrila.core

import java.security.GeneralSecurityException
import javax.crypto.Cipher
import javax.crypto.spec.GCMParameterSpec
import javax.crypto.spec.SecretKeySpec

/** The envelope would be larger than [EnvelopeSealer.MAX_ENVELOPE_BYTES]. */
internal class EnvelopeTooLargeException(val bytes: Int) : Exception("EnvelopeTooLargeException: $bytes bytes")

/**
 * Encrypts an already-built payload into an `NBR1` file (architecture.md,
 * section 3.4): `"NBR1"`, version 1, flags, the 12-byte IV, then the
 * AES-256-GCM ciphertext and its 16-byte tag. The first 6 bytes (magic,
 * version, flags) are the authenticated data. Pure and deterministic for a
 * given key, IV and flags, which is what the shared test vectors check. It
 * is the same as `sealPayload` in `envelope.dart`.
 */
internal object EnvelopeSealer {
  /** Hard cap for the whole file; the same number as `maxEnvelopeBytes` in Dart. */
  const val MAX_ENVELOPE_BYTES = 2097152

  private const val HEADER_LENGTH = 18
  private const val TAG_LENGTH = 16
  private val MAGIC = byteArrayOf(0x4e, 0x42, 0x52, 0x31)

  /**
   * @throws EnvelopeTooLargeException over [MAX_ENVELOPE_BYTES], before encrypting.
   * @throws IllegalArgumentException a key that is not 32 bytes, an IV that is not 12,
   *   or flags outside 0..255.
   */
  fun seal(plain: ByteArray, key: ByteArray, iv: ByteArray, flags: Int): ByteArray {
    require(key.size == 32) { "key must be 32 bytes" }
    require(iv.size == 12) { "iv must be 12 bytes" }
    require(flags in 0..255) { "flags must fit one byte" }
    if (plain.size > MAX_ENVELOPE_BYTES - HEADER_LENGTH - TAG_LENGTH) {
      throw EnvelopeTooLargeException(HEADER_LENGTH + plain.size + TAG_LENGTH)
    }
    val total = HEADER_LENGTH + plain.size + TAG_LENGTH
    val envelope = ByteArray(total)
    MAGIC.copyInto(envelope)
    envelope[4] = 1
    envelope[5] = flags.toByte()
    iv.copyInto(envelope, 6)
    try {
      val cipher = Cipher.getInstance("AES/GCM/NoPadding")
      cipher.init(Cipher.ENCRYPT_MODE, SecretKeySpec(key, "AES"), GCMParameterSpec(TAG_LENGTH * 8, iv))
      cipher.updateAAD(envelope, 0, 6)
      // Ciphertext followed by the tag, straight into the envelope.
      cipher.doFinal(plain, 0, plain.size, envelope, HEADER_LENGTH)
    } catch (e: GeneralSecurityException) {
      throw IllegalStateException("seal failed: $e", e)
    }
    return envelope
  }
}
