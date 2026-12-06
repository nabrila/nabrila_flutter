import CryptoKit
import Foundation

/// The envelope would be larger than `EnvelopeSealer.maxEnvelopeBytes`.
struct EnvelopeTooLarge: Error, Equatable {
  let bytes: Int
}

/// Encrypts an already-built payload into an `NBR1` file (architecture.md,
/// section 3.4): `"NBR1"`, version 1, flags, the 12-byte IV, then the
/// AES-256-GCM ciphertext and its 16-byte tag. The first 6 bytes (magic,
/// version, flags) are the authenticated data. Pure and deterministic for a
/// given key, IV and flags, which is what the shared test vectors check. It
/// is the same as `sealPayload` in `envelope.dart`.
enum EnvelopeSealer {
  /// Hard cap for the whole file; the same number as `maxEnvelopeBytes` in Dart.
  static let maxEnvelopeBytes = 2_097_152

  private static let headerLength = 18
  private static let tagLength = 16

  /// Throws `EnvelopeTooLarge` over `maxEnvelopeBytes` (before encrypting) and
  /// `NativeError("seal_args")` for a key that is not 32 bytes, an IV that is
  /// not 12 or flags outside 0...255.
  static func seal(plain: Data, key: Data, iv: Data, flags: Int) throws -> Data {
    guard key.count == 32, iv.count == 12, (0...255).contains(flags) else {
      throw NativeError(code: "seal_args")
    }
    if plain.count > maxEnvelopeBytes - headerLength - tagLength {
      throw EnvelopeTooLarge(bytes: headerLength + plain.count + tagLength)
    }
    var out = Data(capacity: headerLength + plain.count + tagLength)
    out.append(contentsOf: [0x4e, 0x42, 0x52, 0x31, 0x01, UInt8(flags)])
    out.append(iv)
    do {
      let box = try AES.GCM.seal(
        plain, using: SymmetricKey(data: key), nonce: AES.GCM.Nonce(data: iv),
        authenticating: out.prefix(6))
      out.append(box.ciphertext)
      out.append(box.tag)
      return out
    } catch {
      throw NativeError(code: "seal_failed", message: String(describing: error))
    }
  }
}
