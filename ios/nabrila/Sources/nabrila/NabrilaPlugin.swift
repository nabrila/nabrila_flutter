import Flutter
import UIKit

/// Native side of the SDK: the typed `NabrilaNativeApi` of
/// `pigeons/native_api.dart` (replay encoding, outbox folder, device model,
/// sensitive copy, background time) and the `nabrila/shake` stream. It hands
/// the work to `JpegEncoder`, `VideoEncoder` and `ShakeStream`; the SDK's
/// logic lives in Dart.
///
/// Nothing runs on the main thread: on recent Flutter versions it is also
/// the UI thread, so encoding there would make the app stutter.
public class NabrilaPlugin: NSObject, FlutterPlugin, NabrilaNativeApi {
  private let queue = DispatchQueue(label: "com.nabrila.video", qos: .utility)
  private var shakeHandler: ShakeStreamHandler?

  public static func register(with registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    let instance = NabrilaPlugin()
    instance.queue.async { VideoEncoder.deleteLeftovers() }
    // `jpeg` and `seal` decode their arguments (1.3 MB of pixels per frame) off the main
    // thread, which is also Flutter's UI thread.
    NabrilaNativeApiSetup.setUp(binaryMessenger: messenger, api: instance)
    let handler = ShakeStreamHandler()
    instance.shakeHandler = handler
    FlutterEventChannel(name: "nabrila/shake", binaryMessenger: messenger)
      .setStreamHandler(handler)
    registrar.publish(instance)
  }

  public func detachFromEngine(for registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    NabrilaNativeApiSetup.setUp(binaryMessenger: messenger, api: nil)
    FlutterEventChannel(name: "nabrila/shake", binaryMessenger: messenger)
      .setStreamHandler(nil)
    shakeHandler?.stop()
    shakeHandler = nil
  }

  func supported() throws -> Bool { true }

  func jpeg(rgba: FlutterStandardTypedData, width: Int64, height: Int64, quality: Int64) async throws
    -> FlutterStandardTypedData
  {
    // A frame never waits behind a video, which runs on its own queue.
    try Self.guarded {
      FlutterStandardTypedData(
        bytes: try JpegEncoder.encode(
          rgba: rgba.data, width: Int(width), height: Int(height), quality: Int(quality)))
    }
  }

  func screenshotJpegMayPay(pngBytes: Int64) throws -> Bool {
    ScreenshotJpeg.mayPay(pngBytes: Int(pngBytes))
  }

  func screenshotJpeg(rgba: FlutterStandardTypedData, width: Int64, height: Int64, pngBytes: Int64) async throws
    -> FlutterStandardTypedData?
  {
    ScreenshotJpeg.insteadOf(pngBytes: Int(pngBytes), rgba: rgba.data, width: Int(width), height: Int(height))
      .map { FlutterStandardTypedData(bytes: $0) }
  }

  func seal(
    plain: FlutterStandardTypedData, key: FlutterStandardTypedData, iv: FlutterStandardTypedData,
    flags: Int64
  ) async throws -> FlutterStandardTypedData {
    // AES-GCM of CryptoKit, on the channel's background queue: the report
    // never waits for the pure Dart cipher. Over 2 MB the code says so and
    // the details carry the size; the Dart side then reports it as before.
    do {
      return FlutterStandardTypedData(
        bytes: try EnvelopeSealer.seal(
          plain: plain.data, key: key.data, iv: iv.data, flags: Int(clamping: flags)))
    } catch let error as EnvelopeTooLarge {
      throw PigeonError(
        code: "envelope_too_large", message: "EnvelopeTooLarge: \(error.bytes) bytes",
        details: error.bytes)
    } catch let error as NativeError {
      throw PigeonError(code: error.code, message: error.message, details: nil)
    } catch {
      throw PigeonError(code: "seal_failed", message: String(describing: error), details: nil)
    }
  }

  func video(
    frames: [FlutterStandardTypedData], times: [Int64], width: Int64, height: Int64, bitrate: Int64,
    quality: Double
  ) async throws -> FlutterStandardTypedData {
    let made: Result<FlutterStandardTypedData, Error> = await withCheckedContinuation { done in
      queue.async {
        done.resume(
          returning: Result {
            FlutterStandardTypedData(
              bytes: try VideoEncoder.encode(
                frames: frames.map(\.data), times: times.map { Int($0) }, width: Int(width),
                height: Int(height), quality: quality))
          })
      }
    }
    return try Self.guarded { try made.get() }
  }

  /// Folder where sealed reports wait until the server confirms them:
  /// Application Support, excluded from iCloud backups (see `OutboxFiles`).
  func storageDir() async throws -> String? {
    OutboxFiles.inAppSupport()?.directory.path
  }

  func deviceModel() throws -> String { Self.deviceModel() }

  func systemVersion() throws -> String? { nil }

  func phoneClass() async throws -> NativePhoneClass {
    switch PhoneClass.read() {
    case .low: return .low
    case .normal: return .normal
    case .high: return .high
    }
  }

  func signals() async throws -> NativeSignals {
    // Reads the system's state off the main thread; every read is best effort.
    let directory =
      OutboxFiles.inAppSupport()?.directory
      ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSTemporaryDirectory())
    let read = DeviceSignals.read(directory: directory)
    return NativeSignals(
      lowMemory: read.lowMemory, powerSave: read.powerSave, thermal: Int64(read.thermal),
      freeDiskBytes: read.freeDiskBytes)
  }

  func usage() async throws -> NativeUsage {
    let read = ProcessUsage.read()
    return NativeUsage(
      cpuMicros: read.cpuMicros, memoryBytes: read.memoryBytes, ageMicros: read.ageMicros)
  }

  @MainActor
  func copySensitive(text: String) async throws -> Bool {
    // A link with the report key: kept off the person's other devices (no
    // Universal Clipboard).
    #if targetEnvironment(simulator)
      // `.localOnly` also stops the Simulator from handing the copy to the
      // Mac's clipboard, so the developer could not paste the link there.
      // A Simulator is never a tester's phone: a plain copy.
      UIPasteboard.general.string = text
    #else
      UIPasteboard.general.setItems(
        [["public.utf8-plain-text": text]], options: [.localOnly: true, .expirationDate: Date(timeIntervalSinceNow: 300)])
    #endif
    return true
  }

  @MainActor
  func beginBackground() async throws -> Int64? {
    // Asks iOS for time to finish an upload if the tester leaves the app
    // right after tapping Send; without it the app is frozen in seconds
    // and the report waits for the next launch.
    var id = UIBackgroundTaskIdentifier.invalid
    id = UIApplication.shared.beginBackgroundTask(withName: "nabrila-upload") {
      UIApplication.shared.endBackgroundTask(id)
    }
    return id == .invalid ? nil : Int64(id.rawValue)
  }

  func endBackground(task: Int64) throws {
    DispatchQueue.main.async {
      UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: Int(task)))
    }
  }

  @MainActor
  func debugShake() async throws -> Bool {
    // For integration tests on a Simulator with no window to shake: the
    // key window gets the same shake gesture iOS sends.
    let window = UIApplication.shared.connectedScenes
      .compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow } }.first
    window?.motionEnded(.motionShake, with: nil)
    return window != nil
  }

  /// Runs an encoder and turns its `NativeError` into the error the Dart side
  /// receives (the report then goes out without the replay).
  private static func guarded(_ work: () throws -> FlutterStandardTypedData) throws
    -> FlutterStandardTypedData
  {
    do {
      return try work()
    } catch let error as NativeError {
      throw PigeonError(code: error.code, message: error.message, details: nil)
    } catch {
      throw PigeonError(code: "encode_failed", message: String(describing: error), details: nil)
    }
  }

  /// "apple iphone14,2": the hardware identifier, matched by the remote
  /// replay switch. The Simulator reports the model it imitates.
  private static func deviceModel() -> String {
    if let simulated = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"] {
      return "apple \(simulated)".lowercased()
    }
    var info = utsname()
    uname(&info)
    let machine = withUnsafeBytes(of: &info.machine) { raw in
      String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
    }
    return "apple \(machine)".lowercased()
  }

}

/// Adapts the plain-callback `ShakeStream` to the `nabrila/shake` event channel.
private final class ShakeStreamHandler: NSObject, FlutterStreamHandler {
  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink)
    -> FlutterError?
  {
    ShakeStream.shared.start(owner: self) { events(nil) }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    stop()
    return nil
  }

  func stop() {
    ShakeStream.shared.stop(owner: self)
  }
}
