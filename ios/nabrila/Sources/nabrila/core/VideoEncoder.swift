import AVFoundation
import CoreGraphics
import ImageIO
import VideoToolbox

/// Turns the kept replay frames into one H.264 video when a report is sent.
/// Not thread-safe: each SDK calls it from one serial queue.
enum VideoEncoder {
  private static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

  /// Deletes the videos a process killed mid-encode left behind (matches Android `VideoEncoder.deleteLeftovers`).
  static func deleteLeftovers(in directory: URL = FileManager.default.temporaryDirectory) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    for name in names where name.hasPrefix("nabrila-") && name.hasSuffix(".mp4") {
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
  }

  /// `frames` (JPEGs) at `times` (ms from the first frame) → MP4 bytes, one
  /// H.264 sample per frame at its time.
  /// A constant quality is used where the encoder supports it (measured on
  /// a real 20-frame flow: 63 KB with sharp text, against 134 KB at the
  /// 40 kbps fallback; below that, text softens). iPhones usually take the
  /// bitrate path. The keyframe interval barely changes the size.
  static func encode(
    frames: [Data], times: [Int], width rawWidth: Int, height rawHeight: Int,
    bitrate: Int, quality: Double
  ) throws -> Data {
    guard frames.count == times.count, !frames.isEmpty, rawWidth > 0, rawHeight > 0 else {
      throw NativeError(code: "video_args")
    }
    // Sides that are multiples of 16: H.264 works in 16-pixel blocks and
    // other sides leave a colored edge in some players. The frame is
    // scaled to them (at most 15 pixels, under 2 %), not cropped.
    let width = max(16, rawWidth & ~15)
    let height = max(16, rawHeight & ~15)
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("nabrila-\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }

    guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else {
      throw NativeError(code: "video_writer")
    }
    var compression: [String: Any] = [
      AVVideoProfileLevelKey: AVVideoProfileLevelH264HighAutoLevel,
      AVVideoMaxKeyFrameIntervalKey: 30,
      AVVideoAllowFrameReorderingKey: false,
      AVVideoExpectedSourceFrameRateKey: 1,
    ]
    if supportsQuality {
      let clamped = quality.isFinite ? min(max(quality, 0.0), 1.0) : 0.5
      compression[AVVideoQualityKey] = clamped
    } else {
      compression[AVVideoAverageBitRateKey] = bitrate
    }
    let input = AVAssetWriterInput(
      mediaType: .video,
      outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: width,
        AVVideoHeightKey: height,
        AVVideoCompressionPropertiesKey: compression,
      ])
    input.expectsMediaDataInRealTime = false
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(
      assetWriterInput: input,
      sourcePixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
      ])
    guard writer.canAdd(input) else {
      throw NativeError(code: "video_input")
    }
    writer.add(input)
    guard writer.startWriting() else {
      throw NativeError(code: "video_start", message: writer.error?.localizedDescription)
    }
    writer.startSession(atSourceTime: .zero)

    var last = -1
    for (index, frame) in frames.enumerated() {
      let ms = times[index]
      // Presentation times must strictly increase.
      if ms <= last { continue }
      guard let pool = adaptor.pixelBufferPool,
        let image = decode(frame),
        let buffer = draw(image, pool: pool, width: width, height: height)
      else { continue }
      var waited = 0
      while !input.isReadyForMoreMediaData && waited < 2000 {
        usleep(2000)
        waited += 2
      }
      guard input.isReadyForMoreMediaData else { break }
      if !adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(ms), timescale: 1000)) {
        break
      }
      last = ms
    }
    guard last >= 0 else {
      writer.cancelWriting()
      throw NativeError(code: "video_empty")
    }
    input.markAsFinished()
    // The last frame stays on screen for one more second.
    writer.endSession(atSourceTime: CMTime(value: Int64(last + 1000), timescale: 1000))
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed, let data = try? Data(contentsOf: url) else {
      throw NativeError(code: "video_finish", message: writer.error?.localizedDescription)
    }
    return data
  }

  /// Whether this device's H.264 encoder takes a constant quality. Asked
  /// of VideoToolbox first: an unsupported key would make AVFoundation
  /// raise an exception Swift cannot catch.
  private static let supportsQuality: Bool = {
    var made: VTCompressionSession?
    let status = VTCompressionSessionCreate(
      allocator: nil, width: 320, height: 640, codecType: kCMVideoCodecType_H264,
      encoderSpecification: nil, imageBufferAttributes: nil, compressedDataAllocator: nil,
      outputCallback: nil, refcon: nil, compressionSessionOut: &made)
    guard status == noErr, let session = made else { return false }
    defer { VTCompressionSessionInvalidate(session) }
    var supported: CFDictionary?
    guard VTSessionCopySupportedPropertyDictionary(session, supportedPropertyDictionaryOut: &supported) == noErr,
      let keys = supported as? [String: Any]
    else { return false }
    return keys[kVTCompressionPropertyKey_Quality as String] != nil
  }()

  private static func decode(_ data: Data) -> CGImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }

  private static func draw(_ image: CGImage, pool: CVPixelBufferPool, width: Int, height: Int)
    -> CVPixelBuffer?
  {
    var made: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess,
      let buffer = made
    else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard
      let context = CGContext(
        data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
        bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: rgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    context.interpolationQuality = .medium
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    return buffer
  }
}
