import CoreGraphics
import Foundation
import ImageIO

/// Compresses to JPEG each replay frame while the app runs, and the screenshots
/// of photos (`ScreenshotJpeg`). The SDKs have no JPEG encoder of their own, and
/// PNG frames are about ten times heavier.
enum JpegEncoder {
  private static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

  /// `rgba`, `width`, `height`, `quality` → JPEG bytes. The alpha is ignored:
  /// the frames are opaque screens.
  static func encode(rgba: Data, width: Int, height: Int, quality: Int) throws -> Data {
    guard width > 0, height > 0, (0...100).contains(quality) else {
      throw NativeError(code: "jpeg_input")
    }
    let (pixels, overflowPixels) = width.multipliedReportingOverflow(by: height)
    let (needed, overflowBytes) = pixels.multipliedReportingOverflow(by: 4)
    let (bytesPerRow, overflowRow) = width.multipliedReportingOverflow(by: 4)
    guard !overflowPixels, !overflowBytes, !overflowRow,
      rgba.count >= needed,
      let provider = CGDataProvider(data: rgba as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: bytesPerRow, space: rgb,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else {
      throw NativeError(code: "jpeg_input")
    }
    return try encode(image, quality: quality)
  }

  static func encode(_ image: CGImage, quality: Int) throws -> Data {
    let out = NSMutableData()
    // "public.jpeg" is the type UTType.jpeg names, spelled out: UTType only
    // exists from iOS 14 and the SDKs promise iOS 13.
    guard
      let dest = CGImageDestinationCreateWithData(
        out, "public.jpeg" as CFString, 1, nil)
    else {
      throw NativeError(code: "jpeg_dest")
    }
    let options = [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100] as CFDictionary
    CGImageDestinationAddImage(dest, image, options)
    guard CGImageDestinationFinalize(dest) else {
      throw NativeError(code: "jpeg_encode")
    }
    return out as Data
  }
}
