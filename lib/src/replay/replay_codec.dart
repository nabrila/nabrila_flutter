import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../native_channel.dart';
import '../phone_class.dart';
import 'replay_governor.dart';

/// Native encoders of the replay (`ios/` and `android/` of this package).
///
/// Every method returns null when the native side is missing (widget tests,
/// desktop) or fails, and the caller falls back to PNG frames: a report must
/// never be lost because of the replay.
class ReplayCodec {
  const ReplayCodec();

  static bool _missing = false;

  /// Whether this phone records replays (Android 8 and newer, any iOS the
  /// SDK runs on). Without the native side, frames are kept as PNG.
  Future<bool> supported() async {
    if (_missing) return true;
    try {
      return await nativeApi.supported();
    } on PlatformException catch (e) {
      if (!isNativeMissing(e)) return false;
      _missing = true;
      return true;
    }
  }

  /// Battery saver, heat, memory and free disk, for the governor. Never
  /// throws: without the native side, or when it fails, the phone counts as
  /// fine.
  Future<Signals> signals() async {
    if (_missing) return const Signals();
    try {
      final read = await nativeApi.signals();
      return Signals(
        lowMemory: read.lowMemory,
        powerSave: read.powerSave,
        thermal: read.thermal,
        freeDiskBytes: read.freeDiskBytes,
      );
    } on PlatformException catch (e) {
      if (isNativeMissing(e)) _missing = true;
      return const Signals();
    } on Object {
      return const Signals();
    }
  }

  /// How strong this phone is; null when nobody says.
  Future<PhoneClass?> phoneClass() => PhoneClass.read();

  /// JPEG of an opaque RGBA picture.
  Future<Uint8List?> jpeg(
    Uint8List rgba,
    int width,
    int height, {
    int quality = 60,
  }) => _call('jpeg', () => nativeApi.jpeg(rgba, width, height, quality));

  /// One H.264 MP4 of JPEG [frames], each shown at its [times] entry (ms
  /// from the first frame, increasing), of about [quality] (0 to 1). An
  /// Android encoder that cannot be asked for a quality gets [bitrate].
  Future<Uint8List?> video(
    List<Uint8List> frames,
    List<int> times,
    int width,
    int height, {
    int bitrate = 40000,
    double quality = 0.5,
  }) => _call(
    'video',
    () => nativeApi.video(frames, times, width, height, bitrate, quality),
  );

  Future<Uint8List?> _call(
    String name,
    Future<Uint8List> Function() native,
  ) async {
    if (_missing) return null;
    try {
      return await native();
    } on PlatformException catch (e) {
      if (isNativeMissing(e)) {
        _missing = true;
        return null;
      }
      debugPrint('nabrila: replay $name failed: ${e.code} ${e.message}');
      return null;
    }
  }
}
