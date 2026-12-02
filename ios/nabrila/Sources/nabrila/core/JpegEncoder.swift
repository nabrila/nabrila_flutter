import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// Compresses each replay frame to JPEG while the app runs. The SDKs have no
/// JPEG encoder of their own, and PNG frames are about ten times heavier.
enum JpegEncoder {
  private static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

  /// `rgba`, `width`, `height`, `quality` → JPEG bytes. The alpha is ignored:
  /// the frames are opaque screens.
  static func encode(rgba: Data, width: Int, height: Int, quality: Int) throws -> Data {
    guard rgba.count >= width * height * 4,
      let provider = CGDataProvider(data: rgba as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: rgb,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else {
      throw NativeError(code: "jpeg_input")
    }
    let out = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(
        out, UTType.jpeg.identifier as CFString, 1, nil)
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
