// Definition of the Dart <-> native contract (`android/` and `ios/`).
// Regenerate the three bindings with `./tool/generate_pigeon.sh` after any
// change here; never edit the `*.g.*` files by hand.
import 'package:pigeon/pigeon.dart';

@ConfigurePigeon(
  PigeonOptions(
    dartOut: 'lib/src/native_api.g.dart',
    dartPackageName: 'nabrila',
    kotlinOut: 'android/src/main/kotlin/com/nabrila/sdk/NativeApi.g.kt',
    kotlinOptions: KotlinOptions(package: 'com.nabrila.sdk'),
    swiftOut: 'ios/nabrila/Sources/nabrila/NativeApi.g.swift',
  ),
)
/// What the phone says about its own state right now (T-52): the replay
/// slows down or stops when the phone struggles. It mirrors `Signals` of the
/// shared native core.
class NativeSignals {
  NativeSignals({
    required this.lowMemory,
    required this.powerSave,
    required this.thermal,
    this.freeDiskBytes,
  });

  bool lowMemory;
  bool powerSave;

  /// 0 nominal, 1 fair, 2 serious, 3 critical.
  int thermal;

  /// Free bytes on the app's disk; null when the system does not say.
  int? freeDiskBytes;
}

/// What the SDK asks of the phone: replay encoding, the outbox folder, the
/// device model, the sensitive copy and the time iOS grants to finish an
/// upload. The shake detector keeps its own event channel (`nabrila/shake`).
@HostApi()
abstract class NabrilaNativeApi {
  /// Whether this phone records replays as video (Android 8 and newer, any
  /// iOS the SDK runs on).
  bool supported();

  /// JPEG of an opaque RGBA picture of [width] x [height] pixels; [quality]
  /// goes from 0 to 100.
  @async
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  Uint8List jpeg(Uint8List rgba, int width, int height, int quality);

  /// The `NBR1` envelope of an already-built [plain] payload, encrypted with
  /// the phone's AES-256-GCM (hardware backed). The same bytes as `sealPayload`
  /// for the same [key] (32 bytes), [iv] (12 bytes) and [flags] (0 to 255); an
  /// envelope over 2 MB fails with the code `envelope_too_large` and the size
  /// in its details. On a background queue: the platform thread is also the UI
  /// thread.
  @async
  @TaskQueue(type: TaskQueueType.serialBackgroundThread)
  Uint8List seal(Uint8List plain, Uint8List key, Uint8List iv, int flags);

  /// One H.264 MP4 of JPEG [frames], each shown at its [times] entry (ms
  /// from the first frame).
  @async
  Uint8List video(
    List<Uint8List> frames,
    List<int> times,
    int width,
    int height,
    int bitrate,
    double quality,
  );

  /// The app's private folder, never purged and never backed up, where
  /// sealed reports wait. Null when the phone refuses to make it.
  @async
  String? storageDir();

  /// `"manufacturer model"` in lowercase, matched by the remote replay
  /// switch.
  String deviceModel();

  /// Battery saver, heat, memory and free disk, read off the UI thread. Never
  /// fails: what the system does not say counts as fine.
  @async
  NativeSignals signals();

  /// Copies [text] (a link that carries a report key) so the system hides it
  /// from clipboard previews and other devices. False when it could not.
  @async
  bool copySensitive(String text);

  /// Asks iOS for time to finish an upload in the background; the task id,
  /// or null where there is nothing to ask (Android) or iOS said no.
  @async
  int? beginBackground();

  /// Gives back the time granted by [beginBackground].
  void endBackground(int task);

  /// For integration tests on an iOS Simulator with no window to shake:
  /// sends the key window the shake gesture. False elsewhere.
  @async
  bool debugShake();
}
