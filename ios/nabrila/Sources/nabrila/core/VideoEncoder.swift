import AVFoundation
import CoreGraphics
import ImageIO
import VideoToolbox

/// Turns the kept replay frames into one H.264 video when a report is sent.
/// Not thread-safe: each SDK calls it from one serial queue.
enum VideoEncoder {
  static let processPrefix = "nabrila-\(UUID().uuidString)-"
  private static let rgb = CGColorSpace(name: CGColorSpace.sRGB)!

  /// How the video keeps the colors of the app, named in the file: a player
  /// that has to guess may show others. The pictures carry no name of their
  /// own, so nothing is converted.
  private static let colors: [CFString: Any] = {
    var transfer = kCVImageBufferTransferFunction_ITU_R_709_2
    if #available(iOS 18.0, macOS 15.0, *) { transfer = kCVImageBufferTransferFunction_sRGB }
    return [
      kVTCompressionPropertyKey_ColorPrimaries: kCVImageBufferColorPrimaries_ITU_R_709_2,
      kVTCompressionPropertyKey_TransferFunction: transfer,
      kVTCompressionPropertyKey_YCbCrMatrix: kCVImageBufferYCbCrMatrix_ITU_R_709_2,
    ]
  }()

  /// Deletes the videos a process killed mid-encode left behind (matches Android `VideoEncoder.deleteLeftovers`).
  static func deleteLeftovers(in directory: URL = FileManager.default.temporaryDirectory) {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    for name in names where name.hasPrefix("nabrila-") && name.hasSuffix(".mp4") {
      if name.hasPrefix(processPrefix) { continue }
      try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
    }
  }

  /// `frames` (JPEGs) at `times` (ms from the first frame) → MP4 bytes, one
  /// H.264 sample per frame at its time.
  /// A constant quality is used where the encoder supports it. iPhones usually
  /// only take a bitrate: there `VideoBudget` gives each frame what it needs
  /// for that quality. It stops, and throws, at the first frame after `wanted` says no.
  static func encode(
    frames: [Data], times: [Int], width rawWidth: Int, height rawHeight: Int,
    quality rawQuality: Double, byQuality: Bool = supportsQuality, wanted: () -> Bool = { true }
  ) throws -> Data {
    guard frames.count == times.count, !frames.isEmpty, rawWidth > 0, rawHeight > 0 else {
      throw NativeError(code: "video_args")
    }
    // The picture goes in to the pixel: made smaller to fill whole blocks of
    // 16, its text came out softer and took longer. The encoder completes
    // the blocks by itself and says in the file which part to show. H.264
    // only has no odd sides: there the last line is repeated.
    let picture = (width: rawWidth, height: rawHeight)
    let width = max(16, rawWidth + rawWidth % 2)
    let height = max(16, rawHeight + rawHeight % 2)
    let quality = rawQuality.isFinite ? min(max(rawQuality, 0.0), 1.0) : 0.5
    // Presentation times must strictly increase.
    var last = -1
    let kept = frames.indices.filter { index in
      guard times[index] > last else { return false }
      last = times[index]
      return true
    }
    let shown = kept.map { times[$0] }
    let told =
      byQuality
      ? shown
      : VideoBudget.clock(
        for: VideoBudget.needs(
          of: kept.map { frames[$0] }, width: rawWidth, height: rawHeight, quality: quality))

    let session = try makeSession(width: width, height: height)
    defer { VTCompressionSessionInvalidate(session) }
    var settings = colors
    settings[kVTCompressionPropertyKey_ProfileLevel] = kVTProfileLevel_H264_High_AutoLevel
    settings[kVTCompressionPropertyKey_MaxKeyFrameInterval] = 30
    settings[kVTCompressionPropertyKey_AllowFrameReordering] = false
    settings[kVTCompressionPropertyKey_ExpectedFrameRate] = 1
    settings[kVTCompressionPropertyKey_RealTime] = false
    if byQuality {
      settings[kVTCompressionPropertyKey_Quality] = quality
    } else {
      settings[kVTCompressionPropertyKey_AverageBitRate] = VideoBudget.bitrate
    }
    // One this device does not know is left at its own default.
    for (key, value) in settings { VTSessionSetProperty(session, key: key, value: value as CFTypeRef) }
    guard let pool = VTCompressionSessionGetPixelBufferPool(session) else {
      throw NativeError(code: "video_start")
    }

    let samples = Samples()
    // The report counts on a picture at each of these times. One that cannot be read shows the one
    // before it or, while none came yet, the next one.
    var latest: CVPixelBuffer?
    var waiting: [Int] = []
    for (at, index) in kept.enumerated() {
      guard wanted() else { throw NativeError(code: "video_unwanted") }
      try autoreleasepool {
        waiting.append(at)
        let made = decode(frames[index]).flatMap {
          draw($0, at: picture, pool: pool, width: width, height: height)
        }
        guard let buffer = made ?? latest else { return }
        latest = buffer
        for at in waiting {
          let time = shown[at]
          let status = VTCompressionSessionEncodeFrame(
            session, imageBuffer: buffer,
            presentationTimeStamp: CMTime(value: Int64(told[at]), timescale: 1000),
            duration: .invalid, frameProperties: nil, infoFlagsOut: nil
          ) { status, _, sample in samples.add(sample, at: time, status) }
          guard status == noErr else { throw NativeError(code: "video_encode", message: "\(status)") }
        }
        waiting = []
      }
    }
    VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
    let encoded = try samples.all()
    guard encoded.count == kept.count else { throw NativeError(code: "video_encode") }
    return try write(encoded)
  }

  private static func makeSession(width: Int, height: Int) throws -> VTCompressionSession {
    let source: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey: width,
      kCVPixelBufferHeightKey: height,
    ]
    var made: VTCompressionSession?
    let status = VTCompressionSessionCreate(
      allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
      encoderSpecification: nil, imageBufferAttributes: source as CFDictionary,
      compressedDataAllocator: nil, outputCallback: nil, refcon: nil, compressionSessionOut: &made)
    guard status == noErr, let session = made else {
      throw NativeError(code: "video_start", message: "\(status)")
    }
    return session
  }

  /// What the encoder gives back, on a thread of its own, each at the time it is shown.
  private final class Samples: @unchecked Sendable {
    private let lock = NSLock()
    private var made: [CMSampleBuffer] = []
    private var failure: OSStatus = noErr

    func add(_ sample: CMSampleBuffer?, at ms: Int, _ status: OSStatus) {
      lock.lock()
      defer { lock.unlock() }
      // A dropped picture is detected by the final sample count.
      guard status == noErr, let sample else {
        if status != noErr { failure = status }
        return
      }
      var timing = CMSampleTimingInfo(
        duration: .invalid, presentationTimeStamp: CMTime(value: Int64(ms), timescale: 1000),
        decodeTimeStamp: .invalid)
      var timed: CMSampleBuffer?
      let copied = CMSampleBufferCreateCopyWithNewTiming(
        allocator: nil, sampleBuffer: sample, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
        sampleBufferOut: &timed)
      if let timed { made.append(timed) } else { failure = copied }
    }

    func all() throws -> [CMSampleBuffer] {
      lock.lock()
      defer { lock.unlock() }
      guard failure == noErr else { throw NativeError(code: "video_encode", message: "\(failure)") }
      return made
    }
  }

  /// `samples` in one MP4, as they are.
  private static func write(_ samples: [CMSampleBuffer]) throws -> Data {
    guard let first = samples.first, let last = samples.last else {
      throw NativeError(code: "video_empty")
    }
    let url = FileManager.default.temporaryDirectory
      .appendingPathComponent("\(processPrefix)\(UUID().uuidString).mp4")
    defer { try? FileManager.default.removeItem(at: url) }
    guard let writer = try? AVAssetWriter(outputURL: url, fileType: .mp4) else {
      throw NativeError(code: "video_writer")
    }
    let input = AVAssetWriterInput(
      mediaType: .video, outputSettings: nil, sourceFormatHint: CMSampleBufferGetFormatDescription(first))
    input.expectsMediaDataInRealTime = false
    input.mediaTimeScale = 1000
    guard writer.canAdd(input) else {
      throw NativeError(code: "video_input")
    }
    writer.add(input)
    guard writer.startWriting() else {
      throw NativeError(code: "video_start", message: writer.error?.localizedDescription)
    }
    writer.startSession(atSourceTime: .zero)
    for sample in samples {
      var waited = 0
      while !input.isReadyForMoreMediaData && waited < 2000 {
        usleep(2000)
        waited += 2
      }
      // Missing pictures say less than none: without a video, the report takes single frames.
      guard input.isReadyForMoreMediaData, input.append(sample) else {
        writer.cancelWriting()
        throw NativeError(code: "video_append", message: writer.error?.localizedDescription)
      }
    }
    input.markAsFinished()
    // The last frame stays on screen for one more second.
    let tail = CMTime(value: 1000, timescale: 1000)
    writer.endSession(atSourceTime: CMSampleBufferGetPresentationTimeStamp(last) + tail)
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    guard writer.status == .completed, let data = try? Data(contentsOf: url) else {
      throw NativeError(code: "video_finish", message: writer.error?.localizedDescription)
    }
    return data
  }

  /// Whether this device's H.264 encoder takes a constant quality.
  static let supportsQuality: Bool = {
    guard let session = try? makeSession(width: 320, height: 640) else { return false }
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

  /// `image` at the size of `picture`, in the top left of `width` × `height`,
  /// with its edge repeated over the rest.
  private static func draw(
    _ image: CGImage, at picture: (width: Int, height: Int), pool: CVPixelBufferPool,
    width: Int, height: Int
  ) -> CVPixelBuffer? {
    var made: CVPixelBuffer?
    guard CVPixelBufferPoolCreatePixelBuffer(nil, pool, &made) == kCVReturnSuccess,
      let buffer = made
    else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    let row = CVPixelBufferGetBytesPerRow(buffer)
    guard let base = CVPixelBufferGetBaseAddress(buffer),
      let context = CGContext(
        data: base, width: width, height: height, bitsPerComponent: 8, bytesPerRow: row, space: rgb,
        bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue
          | CGBitmapInfo.byteOrder32Little.rawValue)
    else { return nil }
    context.interpolationQuality = .medium
    let below = height - picture.height
    context.draw(image, in: CGRect(x: 0, y: below, width: picture.width, height: picture.height))
    for x in picture.width..<width {
      for y in 0..<picture.height {
        (base + y * row + x * 4).copyMemory(from: base + y * row + (x - 1) * 4, byteCount: 4)
      }
    }
    for y in picture.height..<height {
      (base + y * row).copyMemory(from: base + (y - 1) * row, byteCount: width * 4)
    }
    return buffer
  }
}
