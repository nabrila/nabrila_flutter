import Flutter
import UIKit

/// Native side of the SDK: the `nabrila/native` channel (replay encoding,
/// outbox folder, device model, sensitive copy, background time) and the
/// `nabrila/shake` stream. It hands the work to `JpegEncoder`,
/// `VideoEncoder` and `ShakeStream`; the SDK's logic lives in Dart.
///
/// Nothing runs on the main thread: on recent Flutter versions it is also
/// the UI thread, so encoding there would make the app stutter.
public class NabrilaPlugin: NSObject, FlutterPlugin {
  private let queue = DispatchQueue(label: "com.nabrila.video", qos: .utility)

  public static func register(with registrar: FlutterPluginRegistrar) {
    let messenger = registrar.messenger()
    // Arguments (1.3 MB of pixels per frame) are decoded off the main
    // thread, which is also Flutter's UI thread.
    let channel = FlutterMethodChannel(
      name: "nabrila/native", binaryMessenger: messenger,
      codec: FlutterStandardMethodCodec.sharedInstance(),
      taskQueue: messenger.makeBackgroundTaskQueue?())
    registrar.addMethodCallDelegate(NabrilaPlugin(), channel: channel)
    FlutterEventChannel(name: "nabrila/shake", binaryMessenger: messenger)
      .setStreamHandler(ShakeStream.shared)
  }

  public func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    let reply: (Any?) -> Void = { value in DispatchQueue.main.async { result(value) } }
    if call.method == "supported" { return reply(true) }
    if call.method == "storageDir" { return reply(Self.storageDir()) }
    if call.method == "deviceModel" { return reply(Self.deviceModel()) }
    if call.method == "debugShake" {
      // For integration tests on a Simulator with no window to shake: the
      // key window gets the same shake gesture iOS sends.
      DispatchQueue.main.async {
        let window = UIApplication.shared.connectedScenes
          .compactMap { ($0 as? UIWindowScene)?.windows.first { $0.isKeyWindow } }.first
        window?.motionEnded(.motionShake, with: nil)
        result(window != nil)
      }
      return
    }
    if call.method == "copySensitive" {
      // A link with the report key: kept off the person's other devices
      // (no Universal Clipboard).
      guard let text = (call.arguments as? [String: Any])?["text"] as? String else {
        return reply(false)
      }
      DispatchQueue.main.async {
        #if targetEnvironment(simulator)
          // `.localOnly` also stops the Simulator from handing the copy to the
          // Mac's clipboard, so the developer could not paste the link there.
          // A Simulator is never a tester's phone: a plain copy.
          UIPasteboard.general.string = text
        #else
          UIPasteboard.general.setItems(
            [["public.utf8-plain-text": text]], options: [.localOnly: true])
        #endif
        result(true)
      }
      return
    }
    if call.method == "beginBackground" {
      // Asks iOS for time to finish an upload if the tester leaves the app
      // right after tapping Send; without it the app is frozen in seconds
      // and the report waits for the next launch.
      DispatchQueue.main.async {
        var id = UIBackgroundTaskIdentifier.invalid
        id = UIApplication.shared.beginBackgroundTask(withName: "nabrila-upload") {
          UIApplication.shared.endBackgroundTask(id)
        }
        result(id == .invalid ? nil : id.rawValue)
      }
      return
    }
    if call.method == "endBackground" {
      if let raw = call.arguments as? Int {
        DispatchQueue.main.async {
          UIApplication.shared.endBackgroundTask(UIBackgroundTaskIdentifier(rawValue: raw))
        }
      }
      return reply(nil)
    }
    guard let args = call.arguments as? [String: Any] else {
      result(FlutterError(code: "bad_args", message: nil, details: nil))
      return
    }
    switch call.method {
    case "jpeg":
      // Already on the background task queue; a frame never waits behind
      // a video, which runs on its own queue.
      reply(JpegEncoder.encode(args))
    case "video":
      queue.async { reply(VideoEncoder.encode(args)) }
    default:
      result(FlutterMethodNotImplemented)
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

  /// Folder where sealed reports wait until the server confirms them:
  /// Application Support (never purged by the system, unlike Caches or
  /// tmp), excluded from iCloud backups.
  private static func storageDir() -> String? {
    guard
      var url = try? FileManager.default.url(
        for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    else { return nil }
    url.appendPathComponent("nabrila-outbox", isDirectory: true)
    do {
      // Readable after the first unlock since boot, so a launch in the
      // background (prewarming, a push) can still send what waits here.
      try FileManager.default.createDirectory(
        at: url, withIntermediateDirectories: true,
        attributes: [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication])
      try? FileManager.default.setAttributes(
        [.protectionKey: FileProtectionType.completeUntilFirstUserAuthentication], ofItemAtPath: url.path)
      var values = URLResourceValues()
      values.isExcludedFromBackup = true
      try url.setResourceValues(values)
    } catch {
      return nil
    }
    return url.path
  }
}
