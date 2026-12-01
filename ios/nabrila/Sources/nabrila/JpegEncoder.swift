import CoreGraphics
import Flutter
import ImageIO
import UniformTypeIdentifiers

/// Compresses each replay frame to JPEG while the app runs. Flutter has no
/// JPEG encoder of its own, and PNG frames are about ten times heavier.
enum JpegEncoder {
  private static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

  /// `{rgba, width, height, quality}` → JPEG bytes. The alpha is ignored:
  /// the frames are opaque screens.
  static func encode(_ args: [String: Any]) -> Any? {
    guard let rgba = (args["rgba"] as? FlutterStandardTypedData)?.data,
      let width = args["width"] as? Int, let height = args["height"] as? Int,
      let quality = args["quality"] as? Int, rgba.count >= width * height * 4,
      let provider = CGDataProvider(data: rgba as CFData),
      let image = CGImage(
        width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
        bytesPerRow: width * 4, space: rgb,
        bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
        provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
    else {
      return FlutterError(code: "jpeg_input", message: nil, details: nil)
    }
    let out = NSMutableData()
    guard
      let dest = CGImageDestinationCreateWithData(
        out, UTType.jpeg.identifier as CFString, 1, nil)
    else {
      return FlutterError(code: "jpeg_dest", message: nil, details: nil)
    }
    let options = [kCGImageDestinationLossyCompressionQuality: Double(quality) / 100] as CFDictionary
    CGImageDestinationAddImage(dest, image, options)
    guard CGImageDestinationFinalize(dest) else {
      return FlutterError(code: "jpeg_encode", message: nil, details: nil)
    }
    return FlutterStandardTypedData(bytes: out as Data)
  }
}
