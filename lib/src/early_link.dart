import 'dart:async';
import 'dart:convert';

import 'package:cryptography/dart.dart';
import 'package:flutter/foundation.dart';

import 'envelope.dart';

/// The `id` the server gives a report, worked out from the bytes that are
/// uploaded: the first 16 bytes of their SHA-256, in base64url with no padding
/// (architecture.md, section 3.3). Mirrored in `src/lib/engine/report-rules.ts`
/// and in the native side of React Native; a shared vector keeps them equal.
String reportIdOf(Uint8List envelope) {
  final digest = const DartSha256().hashSync(envelope).bytes;
  return base64Url.encode(digest.sublist(0, 16)).replaceAll('=', '');
}

/// The link of a report that is still being sent (D57): the link it will
/// have, with the moment it was sealed, so whoever opens it before the report
/// arrives knows how long to wait. `at` stays in the fragment, like the key.
class EarlyLink {
  EarlyLink._(this.id, this.link);

  final String id;
  final String link;

  /// The hash of up to 2 MB runs away from the UI thread.
  static Future<EarlyLink> of(
    SealedReport sealed, {
    required String endpoint,
    required DateTime sealedAt,
  }) async {
    final envelope = sealed.envelope;
    final id = await compute(reportIdOf, envelope, debugLabel: 'nabrila-id');
    final link = buildShareLink(id: id, key: sealed.key, origin: endpoint);
    final at = sealedAt.millisecondsSinceEpoch ~/ 1000;
    return EarlyLink._(id, '$link&at=$at');
  }
}

typedef StartTimer = Timer Function(Duration wait, void Function() then);

/// Tells, once, that an upload is really on its way, and not only started: the
/// connection is open (it took bytes of the report, which it does only after
/// the server answered the handshake) and [steady] later it still moves, or
/// holds the whole report. Without a network, or on one that hangs at the
/// start, it never tells. An attempt that fails starts over. Mirrored in
/// `packages/nabrila-core-js/src/upload-going.ts`.
class UploadGoing {
  UploadGoing(this._onGoing, {this._startTimer = Timer.new});

  final VoidCallback _onGoing;
  final StartTimer _startTimer;
  Timer? _timer;
  bool _isSteady = false;
  bool _tookAll = false;
  bool _over = false;

  static const Duration steady = Duration(seconds: 1);

  /// The connection took a piece of the report; [last] when it was the last.
  void took({required bool last}) {
    if (_over) return;
    _tookAll = last;
    if (_isSteady) return _tell();
    _timer ??= _startTimer(steady, () {
      _isSteady = true;
      if (_tookAll) _tell();
    });
  }

  /// The attempt failed; another one may follow.
  void restart() {
    _timer?.cancel();
    _timer = null;
    _isSteady = false;
    _tookAll = false;
  }

  /// The upload ended: there is nothing left to tell.
  void stop() {
    _over = true;
    _timer?.cancel();
  }

  void _tell() {
    stop();
    _onGoing();
  }
}
