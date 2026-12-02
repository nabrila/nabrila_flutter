import 'package:flutter/services.dart';

import 'native_api.g.dart';

/// The typed client of this package's native side (`android/` and `ios/`):
/// JPEG and video encoding, the outbox folder, the device model, the
/// sensitive copy and the time iOS grants to finish an upload. The contract
/// lives in `pigeons/native_api.dart`; both platforms ship in the same
/// package version, so a change never meets an older native side.
///
/// The shake detector has its own event channel (`nabrila/shake`).
final NabrilaNativeApi nativeApi = NabrilaNativeApi();

/// Whether [error] says there is no native side to answer (widget tests,
/// desktop): Pigeon reports an unanswered channel as `channel-error`.
bool isNativeMissing(Object error) =>
    error is PlatformException && error.code == 'channel-error';
