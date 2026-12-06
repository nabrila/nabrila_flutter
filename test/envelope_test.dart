import 'dart:convert';
import 'dart:isolate';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/envelope.dart';

import 'support/open_envelope.dart';

void main() {
  final manifest = <String, Object?>{
    'schemaVersion': 1,
    'capturedAt': '2026-11-26T14:03:07.120Z',
    'app': {'appName': 'Demo'},
    'device': {'platform': 'android'},
    'events': <Object?>[],
  };
  final png = Uint8List.fromList(List<int>.generate(300, (i) => i & 0xff));

  test('sealReport round-trips with gzip on the JSON only', () async {
    final sealed = await sealReport(manifest: manifest, png: png);
    final e = sealed.envelope;
    expect(utf8.decode(e.sublist(0, 4)), 'NBR1');
    expect(e[4], 1);
    expect(e[5], 1);
    expect(sealed.key.length, 32);
    final opened = await openEnvelope(e, sealed.key);
    expect(opened.manifest, manifest);
    expect(opened.png, png);
  });

  test('every report gets a fresh key and IV', () async {
    final a = await sealReport(manifest: manifest, png: png);
    final b = await sealReport(manifest: manifest, png: png);
    expect(a.key, isNot(b.key));
    expect(a.envelope.sublist(6, 18), isNot(b.envelope.sublist(6, 18)));
  });

  test('an injected Random gives a key and IV that open the report', () async {
    final sealed = await sealReport(
      manifest: manifest,
      png: png,
      random: Random(42),
    );
    final again = await sealReport(
      manifest: manifest,
      png: png,
      random: Random(42),
    );
    // Same random source, same key, IV and bytes: sealing off the UI isolate
    // changes nothing in the envelope.
    expect(sealed.key, again.key);
    expect(sealed.envelope, again.envelope);
    final opened = await openEnvelope(sealed.envelope, sealed.key);
    expect(opened.manifest, manifest);
    expect(opened.png, png);
  });

  test(
    'a manifest the isolate cannot receive is sealed here instead',
    () async {
      final port = ReceivePort();
      addTearDown(port.close);
      // `toJson` makes it valid JSON; the port inside cannot cross isolates.
      final odd = {...manifest, 'odd': _Unsendable(port)};
      final sealed = await sealReport(manifest: odd, png: png);
      final opened = await openEnvelope(sealed.envelope, sealed.key);
      expect(opened.manifest, {...manifest, 'odd': 'ok'});
      expect(opened.png, png);
    },
  );

  test('a report without a picture still opens', () async {
    final sealed = await sealReport(manifest: manifest, png: null);
    final opened = await openEnvelope(sealed.envelope, sealed.key);
    expect(opened.png, isNull);
  });

  test('over 2,097,152 bytes it refuses to build the envelope', () async {
    final random = Random(7);
    final big = Uint8List.fromList(
      List<int>.generate(maxEnvelopeBytes, (_) => random.nextInt(256)),
    );
    await expectLater(
      sealReport(manifest: manifest, png: big),
      throwsA(isA<EnvelopeTooLargeException>()),
    );
  });

  test('a payload that fits exactly under the cap is accepted and one byte more is rejected', () async {
    final iv = Uint8List(12);
    final key = Uint8List(32);
    // envelope = 18 header + payload + 16 tag.
    final room = maxEnvelopeBytes - 18 - 16;
    final envelope = await sealPayload(
      plain: Uint8List(room),
      key: key,
      iv: iv,
      flags: 0,
    );
    expect(envelope.length, maxEnvelopeBytes);
    await expectLater(
      sealPayload(plain: Uint8List(room + 1), key: key, iv: iv, flags: 0),
      throwsA(
        isA<EnvelopeTooLargeException>().having(
          (e) => e.bytes,
          'bytes',
          maxEnvelopeBytes + 1,
        ),
      ),
    );
  });

  test('rejects bad key, IV and flags sizes like the native sealers', () async {
    final plain = Uint8List.fromList([1]);
    await expectLater(
      sealPayload(
        plain: plain,
        key: Uint8List(31),
        iv: Uint8List(12),
        flags: 0,
      ),
      throwsArgumentError,
    );
    await expectLater(
      sealPayload(
        plain: plain,
        key: Uint8List(32),
        iv: Uint8List(11),
        flags: 0,
      ),
      throwsArgumentError,
    );
    await expectLater(
      sealPayload(
        plain: plain,
        key: Uint8List(32),
        iv: Uint8List(12),
        flags: 256,
      ),
      throwsArgumentError,
    );
    await expectLater(
      sealPayload(
        plain: plain,
        key: Uint8List(32),
        iv: Uint8List(12),
        flags: -1,
      ),
      throwsArgumentError,
    );
  });

  test('seals 0-byte and 1-byte plaintexts cleanly', () async {
    final key = Uint8List(32);
    final iv = Uint8List(12);
    expect(
      (await sealPayload(
        plain: Uint8List(0),
        key: key,
        iv: iv,
        flags: 0,
      )).length,
      34,
    );
    expect(
      (await sealPayload(
        plain: Uint8List.fromList([42]),
        key: key,
        iv: iv,
        flags: 0,
      )).length,
      35,
    );
  });

  test('share link puts the key in the fragment, base64url, no padding', () {
    final key = Uint8List.fromList(List<int>.generate(32, (i) => 0x10 + i));
    final link = buildShareLink(id: 'abc_DEF-123', key: key);
    expect(
      link,
      'https://nabrila.com/r/abc_DEF-123#k=EBESExQVFhcYGRobHB0eHyAhIiMkJSYnKCkqKywtLi8',
    );
  });
}

class _Unsendable {
  _Unsendable(this.port);

  final ReceivePort port;

  String toJson() => 'ok';
}
