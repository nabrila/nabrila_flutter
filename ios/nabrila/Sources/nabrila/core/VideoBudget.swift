import Accelerate
import CoreGraphics
import Foundation
import ImageIO

/// What each picture of a replay may weigh, for an encoder that only takes a bitrate.
///
/// Such an encoder spends by the second. The pictures of a list that moves change the most and come a
/// few tenths of a second apart, so they got the fewest bits and their text could not be read. Here
/// each picture is given what it needs, through the clock the encoder is told; the file keeps the real
/// time of every picture.
enum VideoBudget {
  /// What the encoder is told to spend, in bits per second of that clock.
  static let bitrate = 48_000

  /// The most a whole video is meant to weigh. Past it every picture gives up the same share: a softer
  /// minute says more than half a minute.
  static let mostBytes = 900_000.0

  /// Measured with nine recordings of four apps, on an encoder that does take a quality: what it spent
  /// on a picture follows the detail of what changed in it, whatever the app or the size.
  private static let pictureBytes = 2000.0
  private static let detailBytes = 0.01

  /// How far apart, of 255, the grays of a block of 8 x 8 pixels have to be to count as a change.
  private static let sameGray: Float = 3

  private typealias Size = (width: Int, height: Int)

  /// When to tell the encoder each picture comes, in ms: as long after the one before as it takes to
  /// save what it needs at `bitrate`.
  static func clock(for needs: [Double]) -> [Int] {
    let share = min(1, mostBytes / max(1, needs.reduce(0, +)))
    var at = 0.0
    var last = -1
    return needs.enumerated().map { index, need in
      if index > 0 { at += need * share * 8000 / Double(bitrate) }
      // Two pictures never share a time.
      last = max(last + 1, Int(at.rounded()))
      return last
    }
  }

  /// The bytes each of `frames` (JPEGs) needs to look like itself at `quality`, from 0 to 1. One that
  /// cannot be read needs none: the encoder repeats the one before it.
  static func needs(of frames: [Data], width: Int, height: Int, quality: Double) -> [Double] {
    // Half the size says the same, and a JPEG gives it without being decoded whole. In whole blocks.
    let size = (width: max(4, width / 8 * 4), height: max(4, height / 8 * 4))
    // Each tenth of quality asked for takes half as much again.
    let share = pow(60, quality - 0.5)
    var before: [Float]?
    return frames.map { frame in
      autoreleasepool {
        guard let now = grays(of: frame, size) else { return 0 }
        defer { before = now }
        return share * (pictureBytes + detailBytes * newDetail(now, before, size))
      }
    }
  }

  /// How much detail there is where `now` is not as `before`: the sum of the steps between neighbors.
  /// With Accelerate, which takes the same in an app built for debugging.
  private static func newDetail(_ now: [Float], _ before: [Float]?, _ size: Size) -> Double {
    let count = now.count
    let across = vDSP.absolute(vDSP.subtract(now[1...], now[..<(count - 1)])) + [0]
    let down =
      vDSP.absolute(vDSP.subtract(now[size.width...], now[..<(count - size.width)]))
      + [Float](repeating: 0, count: size.width)
    let detail = blocks(vDSP.add(across, down), size)
    guard let before else { return Double(vDSP.sum(detail)) }
    let changed = blocks(vDSP.absolute(vDSP.subtract(now, before)), size)
    var sum = 0.0
    for block in detail.indices where changed[block] > sameGray * 16 { sum += Double(detail[block]) }
    return sum
  }

  /// The sum of each 4 x 4 of `points`, column by column.
  private static func blocks(_ points: [Float], _ size: Size) -> [Float] {
    let four = [Float](repeating: 1, count: 4)
    let rows = vDSP.downsample(points, decimationFactor: 4, filter: four)
    var columns = [Float](repeating: 0, count: rows.count)
    vDSP_mtrans(rows, 1, &columns, 1, vDSP_Length(size.width / 4), vDSP_Length(size.height))
    return vDSP.downsample(columns, decimationFactor: 4, filter: four)
  }

  private static func grays(of frame: Data, _ size: Size) -> [Float]? {
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height),
      ] as [CFString: Any]
    guard let source = CGImageSourceCreateWithData(frame as CFData, nil),
      let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    else { return nil }
    var grays = [UInt8](repeating: 0, count: size.width * size.height)
    let drawn = grays.withUnsafeMutableBytes { bytes -> Bool in
      guard
        let context = CGContext(
          data: bytes.baseAddress, width: size.width, height: size.height, bitsPerComponent: 8,
          bytesPerRow: size.width, space: CGColorSpaceCreateDeviceGray(),
          bitmapInfo: CGImageAlphaInfo.none.rawValue)
      else { return false }
      context.interpolationQuality = .none
      context.draw(small, in: CGRect(x: 0, y: 0, width: size.width, height: size.height))
      return true
    }
    return drawn ? vDSP.integerToFloatingPoint(grays, floatingPointType: Float.self) : nil
  }
}
