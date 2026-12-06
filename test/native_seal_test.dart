import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/envelope.dart';
import 'package:nabrila/src/native_api.g.dart';

import 'support/open_envelope.dart';

// The cipher of a report goes to the phone's own AES-GCM when there is one,
// and to Dart, with the same bytes, when there is not or it misbehaves.

final _channel = BasicMessageChannel<Object?>(
  'dev.flutter.pigeon.nabrila.NabrilaNativeApi.seal',
  NabrilaNativeApi.pigeonChannelCodec,
);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final messenger = binding.defaultBinaryMessenger;
  final manifest = <String, Object?>{
    'schemaVersion': 1,
    'app': {'appName': 'Demo'},
    'events': <Object?>[],
  };
  final png = Uint8List.fromList(List<int>.generate(300, (i) => i & 0xff));

  /// What the report would be without the native side.
  Future<SealedReport> inDart() async {
    debugUseNativeSeal(false);
    final report = await sealReport(
      manifest: manifest,
      png: png,
      random: Random(42),
    );
    debugUseNativeSeal(true);
    return report;
  }

  void answer(Future<Object?> Function(List<Object?> args) handler) =>
      messenger.setMockDecodedMessageHandler<Object?>(
        _channel,
        (message) => handler((message! as List).cast<Object?>()),
      );

  /// A native side that seals like the real one.
  Future<Object?> sealedLikeNative(List<Object?> args) async => <Object?>[
    await sealPayload(
      plain: args[0]! as Uint8List,
      key: args[1]! as Uint8List,
      iv: args[2]! as Uint8List,
      flags: args[3]! as int,
    ),
  ];

  setUp(() => debugUseNativeSeal(true));
  tearDown(() {
    messenger.setMockDecodedMessageHandler(_channel, null);
    debugUseNativeSeal(null);
  });

  test('the native cipher seals the payload it is given', () async {
    final calls = <List<Object?>>[];
    answer((args) {
      calls.add(args);
      return sealedLikeNative(args);
    });
    final sealed = await sealReport(
      manifest: manifest,
      png: png,
      random: Random(42),
    );
    expect(calls, hasLength(1));
    final [plain, key, iv, flags] = calls.single;
    expect(
      plain,
      buildPayload(gzip.encode(utf8.encode(jsonEncode(manifest))), png),
    );
    expect(key, sealed.key);
    expect((iv! as Uint8List).length, 12);
    expect(flags, flagGzipJson);
    expect(sealed.envelope.sublist(6, 18), iv);
    final opened = await openEnvelope(sealed.envelope, sealed.key);
    expect(opened.manifest, manifest);
    expect(opened.png, png);
    // Same key, IV and bytes as sealing in Dart.
    final expected = await inDart();
    expect(sealed.key, expected.key);
    expect(sealed.envelope, expected.envelope);
  });

  test('without a native side Dart seals the same envelope', () async {
    // No handler: the channel is unanswered, as on desktop.
    final sealed = await sealReport(
      manifest: manifest,
      png: png,
      random: Random(42),
    );
    final expected = await inDart();
    expect(sealed.envelope, expected.envelope);
    expect(sealed.key, expected.key);
  });

  test('a missing native side is remembered and not asked again', () async {
    await sealReport(manifest: manifest, png: png);
    var asked = 0;
    answer((args) {
      asked++;
      return sealedLikeNative(args);
    });
    final sealed = await sealReport(manifest: manifest, png: png);
    expect(asked, 0);
    expect((await openEnvelope(sealed.envelope, sealed.key)).png, png);
    // Forgetting it (as a new test or run would) asks again.
    debugUseNativeSeal(true);
    await sealReport(manifest: manifest, png: png);
    expect(asked, 1);
  });

  test('any other native error falls back to Dart, every time', () async {
    var asked = 0;
    answer((_) async {
      asked++;
      return <Object?>['seal_failed', 'boom', null];
    });
    for (var i = 0; i < 2; i++) {
      final sealed = await sealReport(
        manifest: manifest,
        png: png,
        random: Random(42),
      );
      final expected = await inDart();
      expect(sealed.envelope, expected.envelope);
    }
    expect(asked, 2);
  });

  test('a native answer of the wrong length falls back to Dart', () async {
    answer((args) async {
      final sealed =
          (await sealedLikeNative(args) as List).single! as Uint8List;
      return <Object?>[Uint8List.sublistView(sealed, 0, sealed.length - 1)];
    });
    final sealed = await sealReport(
      manifest: manifest,
      png: png,
      random: Random(42),
    );
    final expected = await inDart();
    expect(sealed.envelope, expected.envelope);
  });

  test('a native answer with another header falls back to Dart', () async {
    for (final (index, value) in [(0, 0x58), (4, 2), (5, 0), (6, 0)]) {
      answer((args) async {
        final sealed = Uint8List.fromList(
          (await sealedLikeNative(args) as List).single! as Uint8List,
        )..[index] = value;
        return <Object?>[sealed];
      });
      final sealed = await sealReport(
        manifest: manifest,
        png: png,
        random: Random(42),
      );
      final expected = await inDart();
      expect(sealed.envelope, expected.envelope, reason: 'byte $index');
    }
  });

  test('a report over 2 MB fails before the native side is asked', () async {
    var asked = 0;
    answer((args) {
      asked++;
      return sealedLikeNative(args);
    });
    final random = Random(7);
    final big = Uint8List.fromList(
      List<int>.generate(maxEnvelopeBytes, (_) => random.nextInt(256)),
    );
    await expectLater(
      sealReport(manifest: manifest, png: big),
      throwsA(isA<EnvelopeTooLargeException>()),
    );
    expect(asked, 0);
  });

  test('the checks of sealPayload do not change', () async {
    Future<void> rejects(Uint8List key, Uint8List iv, int flags, String why) =>
        expectLater(
          sealPayload(plain: Uint8List(1), key: key, iv: iv, flags: flags),
          throwsA(
            isA<ArgumentError>().having((e) => e.message, 'message', why),
          ),
        );
    await rejects(Uint8List(31), Uint8List(12), 0, 'key must be 32 bytes');
    await rejects(Uint8List(32), Uint8List(11), 0, 'iv must be 12 bytes');
    await rejects(Uint8List(32), Uint8List(12), 256, 'flags must fit one byte');
    await rejects(Uint8List(32), Uint8List(12), -1, 'flags must fit one byte');
    final room = maxEnvelopeBytes - 18 - 16;
    final fits = await sealPayload(
      plain: Uint8List(room),
      key: Uint8List(32),
      iv: Uint8List(12),
      flags: 0,
    );
    expect(fits.length, maxEnvelopeBytes);
    await expectLater(
      sealPayload(
        plain: Uint8List(room + 1),
        key: Uint8List(32),
        iv: Uint8List(12),
        flags: 0,
      ),
      throwsA(
        isA<EnvelopeTooLargeException>().having(
          (e) => e.bytes,
          'bytes',
          maxEnvelopeBytes + 1,
        ),
      ),
    );
  });
}
