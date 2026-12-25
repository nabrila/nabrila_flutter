import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/services.dart'
    show MissingPluginException, PlatformException;
import 'package:meta/meta.dart' show visibleForTesting;

import 'native_channel.dart';
import 'replay/replay_recorder.dart';
import 'report_types.dart';

export 'report_types.dart' show SealedReport;

/// Hard cap for the whole `NBR1` file (architecture.md, section 3.4).
const int maxEnvelopeBytes = 2097152;

/// Bit 0 of the flags byte: the JSON segment is gzip-compressed.
const int flagGzipJson = 1;

const int _headerLength = 18;
const int _tagLength = 16;

/// The envelope would be larger than [maxEnvelopeBytes].
class EnvelopeTooLargeException implements Exception {
  EnvelopeTooLargeException(this.bytes);

  final int bytes;

  @override
  String toString() => 'EnvelopeTooLargeException: $bytes bytes';
}

/// `[uint32_be json_length][json segment][png][replay…]`. The PNG and the
/// replay are optional.
Uint8List buildPayload(
  List<int> jsonSegment,
  Uint8List? png, [
  List<Uint8List> frames = const [],
]) {
  final framesLength = frames.fold<int>(0, (sum, f) => sum + f.length);
  final out = Uint8List(
    4 + jsonSegment.length + (png?.length ?? 0) + framesLength,
  );
  ByteData.sublistView(out).setUint32(0, jsonSegment.length, Endian.big);
  out.setRange(4, 4 + jsonSegment.length, jsonSegment);
  var at = 4 + jsonSegment.length;
  if (png != null) {
    out.setRange(at, at + png.length, png);
    at += png.length;
  }
  for (final frame in frames) {
    out.setRange(at, at + frame.length, frame);
    at += frame.length;
  }
  return out;
}

/// Room kept for the gzip'd manifest, the header and the GCM tag when the
/// replay frames are fitted into [maxEnvelopeBytes].
const int replayReserveBytes = 96 * 1024;

Uint8List randomBytes(int length, [Random? random]) {
  final source = random ?? Random.secure();
  return Uint8List.fromList(
    List<int>.generate(length, (_) => source.nextInt(256)),
  );
}

/// What every seal checks before encrypting, in Dart, whether the cipher then
/// runs here or on the phone's native side.
void _checkSealInputs(Uint8List plain, Uint8List key, Uint8List iv, int flags) {
  if (key.length != 32) {
    throw ArgumentError.value(key.length, 'key', 'key must be 32 bytes');
  }
  if (iv.length != 12) {
    throw ArgumentError.value(iv.length, 'iv', 'iv must be 12 bytes');
  }
  if (flags < 0 || flags > 255) {
    throw ArgumentError.value(flags, 'flags', 'flags must fit one byte');
  }
  if (plain.length > maxEnvelopeBytes - _headerLength - _tagLength) {
    throw EnvelopeTooLargeException(_headerLength + plain.length + _tagLength);
  }
}

/// Encrypts an already-built payload. Pure and deterministic for a given
/// [key], [iv] and [flags], which is what the shared test vectors check.
Future<Uint8List> sealPayload({
  required Uint8List plain,
  required Uint8List key,
  required Uint8List iv,
  required int flags,
}) async {
  _checkSealInputs(plain, key, iv, flags);
  final header = Uint8List(_headerLength)
    ..setRange(0, 4, const [0x4e, 0x42, 0x52, 0x31])
    ..[4] = 0x01
    ..[5] = flags
    ..setRange(6, _headerLength, iv);
  final box = await AesGcm.with256bits().encrypt(
    plain,
    secretKey: SecretKey(key),
    nonce: iv,
    aad: Uint8List.sublistView(header, 0, 6),
  );
  final cipherText = box.cipherText;
  final mac = box.mac.bytes;
  final total = _headerLength + cipherText.length + mac.length;
  final cipherEnd = _headerLength + cipherText.length;
  return Uint8List(total)
    ..setRange(0, _headerLength, header)
    ..setRange(_headerLength, cipherEnd, cipherText)
    ..setRange(cipherEnd, total, mac);
}

/// Gzips only the JSON, builds the payload and encrypts it with a fresh
/// 32-byte key and a fresh 12-byte IV.
///
/// With a [replay], the moments before the report go after the screenshot:
/// one MP4 when the native encoder made it and it fits, else the newest
/// single frames that fit. Either way the envelope stays under
/// [maxEnvelopeBytes] and the report is never lost because of the replay.
///
/// The replay is packed here, on the app's isolate (it talks to the native
/// side). The gzip and the pure-Dart AES-GCM, which would freeze the screen
/// for over 100 ms on a 2 MB report, run on a short-lived isolate. On Android
/// and iOS the cipher goes to the phone's own AES-GCM instead (a few
/// milliseconds for 2 MB, on a background thread there); the isolate then only
/// gzips and builds the payload. If the native side is missing or fails in any
/// way, the same envelope is made in Dart: the report is never lost for it.
Future<SealedReport> sealReport({
  required Map<String, Object?> manifest,
  required Uint8List? png,
  ReplayTake? replay,
  Random? random,
}) async {
  final original = manifest;
  var blobs = const <Uint8List>[];
  if (replay != null && replay.frames.isNotEmpty) {
    final budget = maxEnvelopeBytes - replayReserveBytes - (png?.length ?? 0);
    final packed = await _packReplay(replay, budget);
    if (packed != null) {
      blobs = packed.blobs;
      // The replay follows the screenshot in the payload.
      manifest = {
        ...manifest,
        'screenshotBytes': png?.length ?? 0,
        'replay': packed.meta,
      };
    }
  }
  final key = randomBytes(32, random);
  final iv = randomBytes(12, random);
  final job = _SealJob(
    manifest: manifest,
    png: png,
    blobs: blobs,
    key: key,
    iv: iv,
  );
  final _SealResult result;
  if (_nativeSealUsable) {
    result = await _sealNatively(job) ?? await _sealOffThread(job);
  } else {
    result = await _sealOffThread(job);
  }
  final tooLarge = result.tooLarge;
  if (tooLarge != null) {
    // The compressed manifest can exceed the reserve. Only the replay is optional.
    if (blobs.isNotEmpty) {
      return sealReport(manifest: original, png: png, random: random);
    }
    throw EnvelopeTooLargeException(tooLarge);
  }
  return SealedReport(envelope: result.envelope!, key: key);
}

/// Plain data for [_seal]: only what can cross to another isolate.
class _SealJob {
  _SealJob({
    required this.manifest,
    required this.png,
    required this.blobs,
    required this.key,
    required this.iv,
  });

  final Map<String, Object?> manifest;
  final Uint8List? png;
  final List<Uint8List> blobs;
  final Uint8List key;
  final Uint8List iv;
}

/// The envelope, or the size that was too large for [maxEnvelopeBytes].
class _SealResult {
  _SealResult.sealed(Uint8List this.envelope) : tooLarge = null;
  _SealResult.large(int this.tooLarge) : envelope = null;

  final Uint8List? envelope;
  final int? tooLarge;
}

/// Gzip, payload and AES-GCM, all in Dart, on a short-lived isolate.
Future<_SealResult> _sealOffThread(_SealJob job) async {
  try {
    return await Isolate.run(() => _seal(job), debugName: 'nabrila-seal');
  } on Object {
    // The isolate could not start or the job could not cross to it: seal
    // here instead, so the report is never lost because of it.
    return _seal(job);
  }
}

Uint8List _payloadOf(_SealJob job) {
  final json = gzip.encode(utf8.encode(jsonEncode(job.manifest)));
  return buildPayload(json, job.png, job.blobs);
}

Future<_SealResult> _seal(_SealJob job) async {
  final plain = _payloadOf(job);
  try {
    return _SealResult.sealed(
      await sealPayload(
        plain: plain,
        key: job.key,
        iv: job.iv,
        flags: flagGzipJson,
      ),
    );
  } on EnvelopeTooLargeException catch (e) {
    return _SealResult.large(e.bytes);
  }
}

bool? _nativeSealOverride;
bool _nativeSealMissing = false;

/// Whether the cipher is tried on the native side: only on a real Android or
/// iOS, and not once it was found missing.
bool get _nativeSealUsable =>
    !_nativeSealMissing &&
    (_nativeSealOverride ?? (Platform.isAndroid || Platform.isIOS));

/// Forces the native cipher on ([true], for tests that mock the channel) or
/// off ([false]), or goes back to deciding by platform ([null]). It also
/// forgets that the native side was missing. Tests only.
@visibleForTesting
void debugUseNativeSeal(bool? value) {
  _nativeSealOverride = value;
  _nativeSealMissing = false;
}

/// The envelope with the cipher on the native side, or null when it must be
/// made in Dart instead (it is missing, it failed, or its answer does not look
/// like the envelope that was asked for). The checks that decide whether the
/// envelope is allowed still run here, before the call, with the same errors.
Future<_SealResult?> _sealNatively(_SealJob job) async {
  Uint8List plain;
  try {
    plain = await Isolate.run(
      () => _payloadOf(job),
      debugName: 'nabrila-payload',
    );
  } on Object {
    plain = _payloadOf(job);
  }
  try {
    _checkSealInputs(plain, job.key, job.iv, flagGzipJson);
  } on EnvelopeTooLargeException catch (e) {
    return _SealResult.large(e.bytes);
  }
  try {
    final envelope = await nativeApi.seal(plain, job.key, job.iv, flagGzipJson);
    if (_looksSealed(envelope, plain.length, job.iv, flagGzipJson)) {
      return _SealResult.sealed(envelope);
    }
  } on MissingPluginException {
    _nativeSealMissing = true;
  } on PlatformException catch (e) {
    if (isNativeMissing(e)) _nativeSealMissing = true;
  } on Object {
    // Anything else the native side does wrong: Dart seals this one.
  }
  return null;
}

/// The cheap part of trusting the native answer: its length and its header
/// (`NBR1`, version 1, flags and IV). The ciphertext cannot be checked
/// without redoing it.
bool _looksSealed(
  Uint8List envelope,
  int plainLength,
  Uint8List iv,
  int flags,
) {
  if (envelope.length != _headerLength + plainLength + _tagLength) return false;
  const magic = [0x4e, 0x42, 0x52, 0x31, 0x01];
  for (var i = 0; i < magic.length; i++) {
    if (envelope[i] != magic[i]) return false;
  }
  if (envelope[5] != flags) return false;
  for (var i = 0; i < iv.length; i++) {
    if (envelope[6 + i] != iv[i]) return false;
  }
  return true;
}

Future<({List<Uint8List> blobs, Map<String, Object?> meta})?> _packReplay(
  ReplayTake replay,
  int budget,
) async {
  if (budget <= 0) return null;
  int at(ReplayFrame f) =>
      max(0, f.at.difference(replay.origin).inMilliseconds);
  int? changed(ReplayFrame f) => switch (f.changedAt) {
    final since? => max(0, since.difference(replay.origin).inMilliseconds),
    null => null,
  };
  var video = await replay.video();
  // Too long for the budget: keep halving to the newest frames.
  while (video != null && video.bytes.length > budget) {
    final fewer = video.frames.length ~/ 2;
    video = fewer < 2 ? null : await replay.video(newest: fewer);
  }
  // Some encoders (Android's software one, for instance) ignore the quality
  // asked for; a video heavier than its own frames is not worth sending.
  if (video != null &&
      video.bytes.length >
          video.frames.fold<int>(0, (sum, f) => sum + f.bytes.length)) {
    video = null;
  }
  if (video != null) {
    return (
      blobs: [video.bytes],
      meta: {
        'format': 'mp4',
        'bytes': video.bytes.length,
        'width': video.width,
        'height': video.height,
        // tMs: real time from the report origin; vMs: time in the video;
        // cMs: when what the picture shows appeared.
        'frames': [
          for (var i = 0; i < video.frames.length; i++)
            {
              'tMs': at(video.frames[i]),
              'vMs': video.times[i],
              'cMs': ?changed(video.frames[i]),
            },
        ],
        'cost': ?replay.cost,
        'motion': ?replay.motion,
        'pace': ?replay.pace,
      },
    );
  }
  final frames = framesWithin(replay.frames, budget);
  if (frames.isEmpty) return null;
  return (
    blobs: [for (final f in frames) f.bytes],
    meta: {
      'format': 'images',
      'frames': [
        for (final f in frames)
          {
            'tMs': at(f),
            'cMs': ?changed(f),
            'bytes': f.bytes.length,
            'format': f.format,
            'width': f.width,
            'height': f.height,
          },
      ],
      'cost': ?replay.cost,
      'motion': ?replay.motion,
      'pace': ?replay.pace,
    },
  );
}

/// `<origin>/r/<id>#k=<base64url key, no padding>`; the origin is
/// `https://nabrila.com` unless the app overrides the endpoint.
String buildShareLink({
  required String id,
  required Uint8List key,
  String origin = 'https://nabrila.com',
}) {
  final k = base64Url.encode(key).replaceAll('=', '');
  final base = origin.endsWith('/')
      ? origin.substring(0, origin.length - 1)
      : origin;
  return '$base/r/${Uri.encodeComponent(id)}#k=$k';
}
