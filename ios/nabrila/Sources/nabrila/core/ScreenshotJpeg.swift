import CoreGraphics
import Foundation

/// When a screenshot travels as a JPEG instead of a PNG, for both SDKs. A screen full of photos weighs
/// a fifth as a JPEG; one of text or flat colors weighs the same or more, and is only sharp as a PNG.
/// `ScreenshotJpeg.kt` has the same numbers: change both.
///
/// It never fails: nil means that the PNG goes, whatever the reason.
enum ScreenshotJpeg {
  private static let quality = 90
  /// The most a JPEG can weigh next to the PNG of the same pixels.
  private static let maxPercent = 60
  /// What it has to save on top of that.
  private static let minSavedBytes = 100_000

  /// Whether a JPEG could save enough next to a PNG this heavy. Most flat screens end here, for free.
  static func mayPay(pngBytes: Int) -> Bool { pngBytes > minSavedBytes }

  static func isClearlyLighter(jpegBytes: Int, pngBytes: Int) -> Bool {
    jpegBytes * 100 <= pngBytes * maxPercent && pngBytes - jpegBytes >= minSavedBytes
  }

  /// The JPEG to send instead of a PNG of `pngBytes` made from the same `rgba`, or nil.
  static func insteadOf(pngBytes: Int, rgba: Data, width: Int, height: Int) -> Data? {
    guard mayPay(pngBytes: pngBytes), width > 0, height > 0,
      // One by one, so that no size overflows.
      width <= rgba.count, height <= rgba.count / width, rgba.count == width * height * 4,
      let solid = solidPixels(rgba, width: width, height: height)
    else { return nil }
    return lighter(try? JpegEncoder.encode(rgba: solid, width: width, height: height, quality: quality), pngBytes)
  }

  /// The same for an `image`, which has to be opaque and sRGB already.
  static func insteadOf(pngBytes: Int, image: CGImage) -> Data? {
    guard mayPay(pngBytes: pngBytes), image.colorSpace?.name == CGColorSpace.sRGB,
      [.none, .noneSkipFirst, .noneSkipLast].contains(image.alphaInfo)
    else { return nil }
    return lighter(try? JpegEncoder.encode(image, quality: quality), pngBytes)
  }

  private static func lighter(_ jpeg: Data?, _ pngBytes: Int) -> Data? {
    guard let bare = jpeg.flatMap(bareJpeg) else { return nil }
    return isClearlyLighter(jpegBytes: bare.count, pngBytes: pngBytes) ? bare : nil
  }
}

/// `rgba` without see-through pixels, or nil when the app left some inside the picture: a JPEG has no
/// transparency and would show them black. The last column or row is one only because the size of the
/// screen was rounded up to whole pixels: it repeats the one next to it.
func solidPixels(_ rgba: Data, width: Int, height: Int) -> Data? {
  let seeThrough = rgba.withUnsafeBytes { bytes in
    stride(from: 3, to: bytes.count, by: 4).filter { bytes[$0] != 0xff }
  }
  if seeThrough.isEmpty { return rgba }
  var solid = [UInt8](rgba)
  for i in seeThrough {
    let (x, y) = (i / 4 % width, i / 4 / width)
    let (fromX, fromY) = (min(x, width - 2), min(y, height - 2))
    guard fromX >= 0, fromY >= 0, x != fromX || y != fromY else { return nil }
    let from = (fromY * width + fromX) * 4
    for channel in 0..<4 { solid[i - 3 + channel] = solid[from + channel] }
  }
  return Data(solid)
}

/// `jpeg` with the picture and nothing else: the system's encoders add EXIF, a color profile (sRGB, what
/// a JPEG without one already is) and notes of their own. Nil when it cannot be read, or when it says
/// that its colors are kept in another way, which only one of those notes tells.
func bareJpeg(_ jpeg: Data) -> Data? {
  let bytes = [UInt8](jpeg)
  guard bytes.count >= 4, bytes[0] == 0xff, bytes[1] == 0xd8 else { return nil }
  var out = Data(capacity: bytes.count)
  out.append(contentsOf: bytes[0..<2])
  var i = 2
  while i + 4 <= bytes.count {
    let marker = bytes[i + 1]
    guard bytes[i] == 0xff, marker != 0xee else { return nil }
    if marker == 0xda {
      out.append(contentsOf: bytes[i...])
      return out
    }
    let length = 2 + (Int(bytes[i + 2]) << 8 | Int(bytes[i + 3]))
    guard length >= 4, i + length <= bytes.count else { return nil }
    if !(0xe1...0xef).contains(marker), marker != 0xfe { out.append(contentsOf: bytes[i..<i + length]) }
    i += length
  }
  return nil
}
