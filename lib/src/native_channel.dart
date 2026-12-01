import 'package:flutter/services.dart';

/// The one method channel to this package's native side (`android/` and
/// `ios/`): JPEG and video encoding, the outbox folder, the device model,
/// the sensitive copy and the time iOS grants to finish an upload. Its name
/// matches `NabrilaPlugin` on both platforms, which ship in the same
/// package version, so a rename never meets an older native side.
///
/// The shake detector has its own event channel (`nabrila/shake`).
const MethodChannel nativeChannel = MethodChannel('nabrila/native');
