import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/capture.dart';
import 'package:nabrila/src/capture_overlay.dart';
import 'package:nabrila/src/delivery.dart';
import 'package:nabrila/src/envelope.dart';
import 'package:nabrila/src/annotation_canvas.dart';
import 'package:nabrila/src/events.dart';
import 'package:nabrila/src/floating_button.dart';
import 'package:nabrila/src/guard.dart';
import 'package:nabrila/src/l10n.dart';
import 'package:nabrila/src/manifest.dart';
import 'package:nabrila/src/masking/clip_radius.dart';
import 'package:nabrila/src/outbox.dart';
import 'package:nabrila/src/redaction.dart';
import 'package:nabrila/src/replay/replay_codec.dart';
import 'package:nabrila/src/replay/replay_governor.dart';
import 'package:nabrila/src/replay/replay_masks.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';
import 'package:nabrila/src/runtime.dart';
import 'package:nabrila/src/uploader.dart';

import 'support/open_envelope.dart';

const _green = Color(0xFF00FF00);
const _white = Color(0xFFFFFFFF);

class _HookedCodec extends ReplayCodec {
  _HookedCodec(this.onJpeg);
  final void Function() onJpeg;
  bool called = false;

  @override
  Future<bool> supported() async => true;

  @override
  Future<Signals> signals() async => const Signals();

  @override
  Future<Uint8List?> jpeg(
    Uint8List rgba,
    int width,
    int height, {
    int quality = 60,
  }) async {
    called = true;
    onJpeg();
    return Uint8List.fromList([0xFF, 0xD8, 0xFF, 0xD9]);
  }
}

class _PixelShot {
  _PixelShot(this.width, this.height, this.rgba);
  final int width;
  final int height;
  final ByteData rgba;

  int countColor(Color color, {int tol = 20}) {
    final wr = (color.r * 255).round();
    final wg = (color.g * 255).round();
    final wb = (color.b * 255).round();
    var count = 0;
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final i = (y * width + x) * 4;
        if ((rgba.getUint8(i) - wr).abs() <= tol &&
            (rgba.getUint8(i + 1) - wg).abs() <= tol &&
            (rgba.getUint8(i + 2) - wb).abs() <= tol) {
          count++;
        }
      }
    }
    return count;
  }
}

Future<_PixelShot> _captureShot(WidgetTester tester, GlobalKey key) async {
  final boundary =
      key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
  return (await tester.runAsync(() async {
    final future = captureBoundary(
      boundary,
      1,
      root: key.currentContext! as Element,
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    final cap = (await future)!;
    final data = (await cap.image.toByteData())!;
    final shot = _PixelShot(cap.image.width, cap.image.height, data);
    cap.dispose();
    return shot;
  }))!;
}

SealedReport _sealedReport(int seed, {int size = 64}) => SealedReport(
  envelope: Uint8List.fromList(
    List<int>.generate(size, (i) => (i + seed) % 256),
  ),
  key: Uint8List.fromList(List<int>.generate(32, (i) => i)),
);

void main() {
  group('P0 visual masking leaks', () {
    testWidgets(
      'Visibility(visible: false, replacement: ...) still masks private widgets inside replacement',
      (tester) async {
        final key = GlobalKey();
        final controller = TextEditingController(text: 'TOPSECRET');
        addTearDown(controller.dispose);
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: _white,
                body: Visibility(
                  visible: false,
                  replacement: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const NabrilaMask(
                        child: Text(
                          'SECRET',
                          style: TextStyle(color: _green, fontSize: 18),
                        ),
                      ),
                      SizedBox(
                        width: 200,
                        height: 36,
                        child: EditableText(
                          controller: controller,
                          focusNode: FocusNode(),
                          style: const TextStyle(color: _green, fontSize: 18),
                          cursorColor: _white,
                          backgroundCursorColor: _white,
                        ),
                      ),
                    ],
                  ),
                  child: const Text('hidden'),
                ),
              ),
            ),
          ),
        );
        final root = key.currentContext! as Element;
        final box = root.findRenderObject()! as RenderBox;
        expect(scanMasks(root, box).shapes, isNotEmpty);
        final shot = await _captureShot(tester, key);
        expect(shot.countColor(_green), 0);
      },
    );

    testWidgets(
      'asymmetric BorderRadius never rounds sharp corners of a mask and exposes pixels',
      (tester) async {
        final key = GlobalKey();
        final boxKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: _white,
                body: Align(
                  alignment: Alignment.topLeft,
                  child: ClipRRect(
                    borderRadius: const BorderRadius.only(
                      topLeft: Radius.circular(24),
                    ),
                    child: NabrilaMask.solid(
                      key: boxKey,
                      child: const ColoredBox(
                        color: _green,
                        child: SizedBox(width: 100, height: 100),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final maskBox = boxKey.currentContext!.findRenderObject()! as RenderBox;
        // Bottom-right corner is square (radius 0), so safe uniform radius must be 0.
        expect(clipRadiusOf(maskBox), 0);
        final shot = await _captureShot(tester, key);
        expect(shot.countColor(_green), 0);
      },
    );

    testWidgets(
      'clipBehavior: Clip.none never rounds mask corners and exposes unmasked corner pixels',
      (tester) async {
        final key = GlobalKey();
        final boxKey = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: _white,
                body: Align(
                  alignment: Alignment.topLeft,
                  child: PhysicalModel(
                    color: _white,
                    borderRadius: BorderRadius.circular(24),
                    clipBehavior: Clip.none,
                    child: NabrilaMask.solid(
                      key: boxKey,
                      child: const ColoredBox(
                        color: _green,
                        child: SizedBox(width: 100, height: 100),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final maskBox = boxKey.currentContext!.findRenderObject()! as RenderBox;
        expect(clipRadiusOf(maskBox), 0);
        final shot = await _captureShot(tester, key);
        expect(shot.countColor(_green), 0);
      },
    );

    testWidgets(
      'ShapeDecoration(image:) inside NabrilaMask and BoxDecoration(image:) under maskImages: true are masked',
      (tester) async {
        final pngBytes = (await tester.runAsync(() async {
          final rec = ui.PictureRecorder();
          Canvas(
            rec,
          ).drawRect(const Rect.fromLTWH(0, 0, 2, 2), Paint()..color = _green);
          final pic = rec.endRecording();
          final img = await pic.toImage(2, 2);
          final bytes = (await img.toByteData(format: ui.ImageByteFormat.png))!
              .buffer
              .asUint8List();
          img.dispose();
          pic.dispose();
          return bytes;
        }))!;
        final provider = MemoryImage(pngBytes);

        // Case 1: ShapeDecoration(image: ...) inside NabrilaMask(skeleton)
        final key1 = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key1,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: _white,
                body: NabrilaMask(
                  child: Container(
                    width: 80,
                    height: 80,
                    decoration: ShapeDecoration(
                      shape: const CircleBorder(),
                      image: DecorationImage(image: provider),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        final root1 = key1.currentContext! as Element;
        final box1 = root1.findRenderObject()! as RenderBox;
        expect(scanMasks(root1, box1).shapes, isNotEmpty);

        // Case 2: BoxDecoration(image: ...) (like CircleAvatar) under maskImages: true
        final key2 = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key2,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: _white,
                body: Container(
                  width: 80,
                  height: 80,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    image: DecorationImage(image: provider),
                  ),
                ),
              ),
            ),
          ),
        );
        final root2 = key2.currentContext! as Element;
        final box2 = root2.findRenderObject()! as RenderBox;
        expect(scanMasks(root2, box2, maskImages: true).shapes, isNotEmpty);
      },
    );
  });

  group('P0 redaction and manifest privacy', () {
    test('sanitizeUrl redacts emails, JWTs and tokens in query values', () {
      const jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abcdefghijk';
      expect(
        sanitizeUrl(
          Uri.parse('https://api.example.com/users?email=ana@example.com&p=1'),
        ),
        'https://api.example.com/users?email=[REDACTED]&p=1',
      );
      expect(
        sanitizeUrl(
          Uri.parse('https://api.example.com/users?q=ana%40example.com'),
        ),
        'https://api.example.com/users?q=[REDACTED]',
      );
      expect(
        sanitizeUrl(Uri.parse('https://api.example.com/cb?state=$jwt')),
        'https://api.example.com/cb?state=[REDACTED]',
      );
      expect(
        sanitizeUrl(
          Uri.parse('https://api.example.com/search?ana@example.com'),
        ),
        'https://api.example.com/search?[REDACTED]',
      );
    });

    test('sanitizeBody redacts URL-encoded emails in form bodies', () {
      final out = sanitizeBody('email=ana%40example.com&name=ana')!;
      expect(out, isNot(contains('ana%40example.com')));
      expect(out, isNot(contains('ana@example.com')));
      expect(out, contains('name=ana'));
    });

    test('redactText redacts 5-part JWE tokens', () {
      const jwe =
          'eyJhbGciOiJkaXIiLCJlbmMiOiJBMjU2R0NNIn0..ZHVtbXlpdjEyMzQ1Ng.Y2lwaGVydGV4dF9zZWNyZXQ.dGFnMTIzNDU2Nzg';
      final out = redactText('auth=$jwe done');
      expect(out, isNot(contains('Y2lwaGVydGV4dF9zZWNyZXQ')));
      expect(out, isNot(contains('dGFnMTIzNDU2Nzg')));
    });

    test(
      'putContext checks sensitivity before clipping and redacts values',
      () {
        final ctx = <String, String>{};
        putContext(
          ctx,
          'organization_billing_primary_access_token',
          'live_secret',
        );
        expect(ctx.values.single, redacted);

        putContext(ctx, 'user', 'mail ana@example.com Bearer abcdefgh12345678');
        expect(ctx['user'], isNot(contains('ana@example.com')));
        expect(ctx['user'], isNot(contains('abcdefgh12345678')));
      },
    );

    test('sanitizeHeaders handles relative and protocol-relative Location redirects without corruption or leaks', () {
      final rel = sanitizeHeaders({
        'Location': ['/cb?code=secret_oauth&page=1#access_token=tok999'],
      });
      expect(rel['location'], '/cb?code=[REDACTED]&page=1');

      final protoRel = sanitizeHeaders({
        'Location': ['//admin:hunter2@10.0.0.1/cb?code=secret#tok=abc'],
      });
      expect(protoRel['location'], '//10.0.0.1/cb?code=[REDACTED]');
    });

    test(
      'routeName redacts emails, JWTs and long mixed tokens in path segments',
      () {
        const jwt = 'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abcdefghijk';
        expect(routeName('/reset/$jwt?next=home'), '/reset/[REDACTED]');
        expect(
          routeName('/users/alice@example.com/settings#tab'),
          '/users/[REDACTED]/settings',
        );
        expect(
          routeName('/magic/ab12cd34ef56gh78ij90kl12mn34'),
          '/magic/[REDACTED]',
        );
        expect(
          routeName('/users/42/orders/550e8400-e29b-41d4-a716-446655440000'),
          '/users/42/orders/550e8400-e29b-41d4-a716-446655440000',
        );
      },
    );

    test('recordLog and recordPrint redact secrets BEFORE clipping at maxLogMessage boundary', () {
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        client: MockClient((_) async => http.Response('ok', 200)),
      );
      final padEmail = 'a' * (maxLogMessage - 8);
      runtime.recordLog('info', '${padEmail}ana@example.com');
      final padBearer = 'b' * (maxLogMessage - 10);
      runtime.recordPrint('${padBearer}Bearer secret12345678');
      final logs = runtime.buffer.toJson();
      expect(logs[0]['message'], isNot(contains('ana@')));
      expect(logs[1]['message'], isNot(contains('secret')));
    });
  });

  group('P0 replay lifecycle & packing', () {
    testWidgets(
      'ReplayRecorder clear() during an in-flight encode discards the stale frame',
      (tester) async {
        final key = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: key,
            child: const MaterialApp(
              debugShowCheckedModeBanner: false,
              home: Scaffold(
                backgroundColor: _white,
                body: ColoredBox(
                  color: _green,
                  child: SizedBox(width: 40, height: 40),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        late final ReplayRecorder recorder;
        final codec = _HookedCodec(() => recorder.clear());
        recorder = ReplayRecorder(
          options: const NabrilaReplay(maxSide: 4000),
          codec: codec,
        );
        await tester.runAsync(
          () => recorder.debugCaptureNow(() => key.currentContext),
        );
        expect(codec.called, isTrue);
        expect(recorder.frames, isEmpty);
      },
    );

    testWidgets('ReplayRecorder does not freeze when clock jumps backwards', (
      tester,
    ) async {
      final key = GlobalKey();
      await tester.pumpWidget(
        RepaintBoundary(
          key: key,
          child: const MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(backgroundColor: _white, body: SizedBox.expand()),
          ),
        ),
      );
      var now = DateTime.utc(2026, 11, 26, 12, 0, 0);
      final recorder = ReplayRecorder(
        options: const NabrilaReplay(frameInterval: Duration(seconds: 1)),
        clock: () => now,
      );
      recorder.attach(() => key.currentContext);
      addTearDown(recorder.detach);
      recorder.interaction();
      // Clock jumps backwards 1 hour: wait must not stay stuck in burst mode (400ms) for 1 hour.
      now = now.subtract(const Duration(hours: 1));
      expect(recorder.debugWaitAt(now), const Duration(seconds: 1));
    });

    testWidgets(
      'takeFor(null) anchors origin at first replay frame instead of collapsing all tMs to 0',
      (tester) async {
        final key = GlobalKey();
        Widget screen(String label) => RepaintBoundary(
          key: key,
          child: MaterialApp(
            debugShowCheckedModeBanner: false,
            home: Scaffold(body: Text(label)),
          ),
        );
        await tester.pumpWidget(screen('frame'));
        var now = DateTime.utc(2026, 11, 26, 12, 0, 0);
        final recorder = ReplayRecorder(clock: () => now);
        await tester.runAsync(
          () => recorder.debugCaptureNow(() => key.currentContext, keep: true),
        );
        now = now.add(const Duration(milliseconds: 1200));
        await tester.pumpWidget(screen('frame 2'));
        await tester.runAsync(
          () => recorder.debugCaptureNow(() => key.currentContext, keep: true),
        );
        now = now.add(const Duration(milliseconds: 1400));
        await tester.pumpWidget(screen('frame 3'));
        await tester.runAsync(
          () => recorder.debugCaptureNow(() => key.currentContext, keep: true),
        );

        final take = recorder.takeFor(null);
        expect(take, isNotNull);
        expect(take!.origin, DateTime.utc(2026, 11, 26, 12, 0, 0));

        final opened = await tester.runAsync(() async {
          final sealed = await sealReport(
            manifest: {'schemaVersion': 1, 'events': <Object>[]},
            png: Uint8List.fromList([1, 2, 3]),
            replay: take,
          );
          return openEnvelope(sealed.envelope, sealed.key);
        });
        final replay = opened!.manifest['replay']! as Map<String, Object?>;
        final frames = (replay['frames']! as List).cast<Map<String, Object?>>();
        expect(frames.map((f) => f['tMs']), [0, 1200, 2600]);
      },
    );
  });

  group('P0 outbox, delivery and uploader', () {
    late Directory dir;
    late DateTime now;

    setUp(() {
      SdkGuard.restart();
      dir = Directory.systemTemp.createTempSync('nabrila-adv-test');
      now = DateTime.utc(2026, 11, 26, 12);
    });
    tearDown(() => dir.deleteSync(recursive: true));

    test('outbox.add never evicts newly added report on backwards clock jump and never deletes sent unseen entries for bytes', () async {
      final outbox = ReportOutbox(dir, clock: () => now, maxBytes: 150);
      // Add a sent unseen report (0 envelope bytes).
      final sent = await outbox.add(
        _sealedReport(1, size: 100),
        appKey: 'nbr_a',
        endpoint: 'https://nabrila.com',
      );
      await sent.markSent(id: 'rep_sent', keyPending: false, shown: false);
      // Add two waiting reports totaling 200 bytes (> 150 maxBytes): the sent report has 0 bytes and must stay!
      now = now.add(const Duration(seconds: 1));
      await outbox.add(
        _sealedReport(2, size: 100),
        appKey: 'nbr_a',
        endpoint: 'https://nabrila.com',
      );
      now = now.add(const Duration(seconds: 1));
      final newest = await outbox.add(
        _sealedReport(3, size: 100),
        appKey: 'nbr_a',
        endpoint: 'https://nabrila.com',
      );
      final names = (await outbox.pending()).map((p) => p.name).toList();
      expect(names, contains(sent.name));
      expect(names, contains(newest.name));

      // Now fill to maxReports and jump clock backwards before adding one more.
      final dir2 = Directory.systemTemp.createTempSync('nabrila-adv-test-2');
      addTearDown(() => dir2.deleteSync(recursive: true));
      final outbox2 = ReportOutbox(dir2, clock: () => now);
      for (var i = 0; i < ReportOutbox.maxReports; i++) {
        now = now.add(const Duration(seconds: 1));
        await outbox2.add(
          _sealedReport(i),
          appKey: 'nbr_a',
          endpoint: 'https://nabrila.com',
        );
      }
      now = now.subtract(const Duration(hours: 2));
      final latest = await outbox2.add(
        _sealedReport(99),
        appKey: 'nbr_a',
        endpoint: 'https://nabrila.com',
      );
      expect(
        (await outbox2.pending()).map((p) => p.name),
        contains(latest.name),
      );
    });

    test('seen() after background storeKeyLater() deletes entry instead of resurrecting keyPending', () async {
      var putStatus = 503;
      final client = MockClient((req) async {
        if (req.method == 'PUT') return http.Response('', putStatus);
        return http.Response(
          jsonEncode({
            'id': 'rep1',
            'keyCustody': 'server',
            'keyToken': 'tok1',
          }),
          201,
        );
      });
      final d = ReportDelivery(
        client: client,
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_test',
        storageDir: () async => dir,
        clock: () => now,
        sleep: (_) async {},
      );
      addTearDown(d.dispose);

      final pending = (await d.keep(_sealedReport(1)))!;
      d.release(pending);
      await d.drain();
      expect(d.delivered.value, hasLength(1));
      final announced = d.delivered.value.first;

      putStatus = 204;
      now = now.add(const Duration(minutes: 2));
      await d.drain();

      await d.seen(announced, dismiss: true);
      expect(dir.listSync(), isEmpty);
    });

    test('discardAll() while storeKeyLater() is in flight does not resurrect file, and claimed failed report is deleted on release', () async {
      var allowPut = Completer<void>();
      var putStarted = false;
      var failPost = true;
      var postCount = 0;
      final client = MockClient((req) async {
        if (req.method == 'PUT') {
          if (!putStarted) {
            return http.Response('', 503);
          }
          await allowPut.future;
          return http.Response('', 503);
        }
        postCount++;
        if (failPost) throw const SocketException('offline');
        return http.Response(
          jsonEncode({
            'id': 'rep1',
            'keyCustody': 'server',
            'keyToken': 'tok1',
          }),
          201,
        );
      });
      final d = ReportDelivery(
        client: client,
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_test',
        storageDir: () async => dir,
        clock: () => now,
        sleep: (_) async {},
      );
      addTearDown(d.dispose);

      // Part 1: claimed report fails and is saved; discardAll() runs before release().
      final claimed = (await d.keep(_sealedReport(1)))!;
      final outcome = await d.deliver(_sealedReport(1), claimed);
      expect(outcome.saved, isTrue);
      await d.discardAll();
      failPost = false;
      postCount = 0;
      d.release(claimed);
      now = now.add(const Duration(minutes: 2));
      await d.drain();
      expect(postCount, 0);
      expect(dir.listSync(), isEmpty);

      // Part 2: discardAll() while storeKeyLater is in flight.
      final p2 = (await d.keep(_sealedReport(2)))!;
      d.release(p2);
      await d.drain(); // uploads report, PUT returns 503.
      putStarted = true;
      now = now.add(const Duration(minutes: 2));
      final draining = d.drain();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      await d.discardAll();
      allowPut.complete();
      await draining;
      expect(dir.listSync(), isEmpty);
    });

    test('uploader disables redirects and caps response body bytes', () async {
      bool? followed;
      final client = MockClient.streaming((req, _) async {
        followed = req.followRedirects;
        // Stream 1 MB of garbage as a rogue captive portal would.
        final chunk = Uint8List(32 * 1024);
        return http.StreamedResponse(
          Stream.fromIterable(List.filled(32, chunk)),
          200,
        );
      });
      await expectLater(
        () => uploadReport(
          client: client,
          endpoint: 'https://nabrila.com',
          appKey: 'nbr_test',
          sealed: _sealedReport(1),
        ),
        throwsA(isA<UploadException>()),
      );
      expect(followed, isFalse);
    });

    test(
      'uploader stops consuming response stream once 64 KiB cap is reached',
      () async {
        var chunksDelivered = 0;
        final client = MockClient.streaming((req, _) async {
          Stream<List<int>> infinite() async* {
            final chunk = Uint8List(32 * 1024);
            for (var i = 0; i < 100; i++) {
              chunksDelivered++;
              yield chunk;
            }
          }

          return http.StreamedResponse(infinite(), 200);
        });
        await expectLater(
          () => uploadReport(
            client: client,
            endpoint: 'https://nabrila.com',
            appKey: 'nbr_test',
            sealed: _sealedReport(1),
          ),
          throwsA(isA<UploadException>()),
        );
        // 2 chunks = 64 KiB; stream must be cancelled instead of reading all 100 chunks.
        expect(chunksDelivered, lessThanOrEqualTo(3));
      },
    );

    test('discardAll() during drainOnce() stops iterating old-epoch items so later reports never upload keys or resurrect', () async {
      final firstPost = Completer<void>();
      var postStarted = false;
      final methods = <String>[];
      final outbox = ReportOutbox(dir, clock: () => now);
      await outbox.add(
        _sealedReport(1),
        appKey: 'nbr_test',
        endpoint: 'https://nabrila.com',
      );
      now = now.add(const Duration(milliseconds: 10));
      final sentB = await outbox.add(
        _sealedReport(2),
        appKey: 'nbr_test',
        endpoint: 'https://nabrila.com',
      );
      await sentB.markSent(
        id: 'rep_discarded',
        keyPending: true,
        keyToken: 'tok_discarded',
        shown: false,
      );

      final client = MockClient((req) async {
        methods.add(req.method);
        if (req.method == 'POST') {
          postStarted = true;
          await firstPost.future;
          return http.Response(jsonEncode({'id': 'rep1'}), 201);
        }
        return http.Response('', 503);
      });
      final d = ReportDelivery(
        client: client,
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_test',
        storageDir: () async => dir,
        clock: () => now,
        sleep: (_) async {},
      );
      addTearDown(d.dispose);

      final draining = d.drain();
      while (!postStarted) {
        await Future<void>.delayed(const Duration(milliseconds: 5));
      }
      await d.discardAll();
      expect(dir.listSync(), isEmpty);

      firstPost.complete();
      await draining;
      expect(methods, ['POST']);
      expect(d.delivered.value, isEmpty);
      expect(dir.listSync(), isEmpty);
    });

    test('PlanHolds wakes persisted plan-held reports after a cold restart when foreground deliver succeeds first', () async {
      final d1 = ReportDelivery(
        client: MockClient(
          (_) async => http.Response(jsonEncode({'error': 'quota'}), 429),
        ),
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_test',
        storageDir: () async => dir,
        clock: () => now,
        sleep: (_) async {},
      );
      addTearDown(d1.dispose);
      final held = (await d1.keep(_sealedReport(1)))!;
      await d1.deliver(_sealedReport(1), held);
      d1.release(held);
      await d1.drain();
      d1.dispose();

      // Cold restart: new ReportDelivery pointing at same dir, plan now allows uploads.
      now = now.add(const Duration(seconds: 2));
      var posts = 0;
      final d2 = ReportDelivery(
        client: MockClient((_) async {
          posts++;
          return http.Response(jsonEncode({'id': 'ok$posts'}), 201);
        }),
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_test',
        storageDir: () async => dir,
        clock: () => now,
        sleep: (_) async {},
      );
      addTearDown(d2.dispose);

      final fresh = (await d2.keep(_sealedReport(2)))!;
      final outcome = await d2.deliver(_sealedReport(2), fresh);
      expect(outcome.result, isNotNull);
      d2.release(fresh);
      await d2.drain();
      expect(posts, 2);
    });

    test(
      'PendingReport.failed() after remove() never resurrects deleted .json',
      () async {
        final outbox = ReportOutbox(dir, clock: () => now);
        final pending = await outbox.add(
          _sealedReport(1),
          appKey: 'nbr_test',
          endpoint: 'https://nabrila.com',
        );
        await pending.remove();
        expect(dir.listSync(), isEmpty);

        await pending.failed();
        expect(dir.listSync(), isEmpty);
      },
    );

    test('corrupt JSON with negative attempts is rejected instead of throwing ArgumentError on bit-shift', () async {
      await File('${dir.path}/corrupt.nbr').writeAsBytes([1, 2, 3]);
      await File('${dir.path}/corrupt.json').writeAsString(
        jsonEncode({
          'v': 1,
          'key': base64Encode(List<int>.filled(32, 7)),
          'appKey': 'nbr_test',
          'endpoint': 'https://nabrila.com',
          'createdAt': now.toIso8601String(),
          'attempts': -5,
          'nextAt': now.toIso8601String(),
          'sentId': null,
          'expiresAt': null,
          'keyPending': false,
          'keyToken': null,
          'shown': false,
        }),
      );
      final outbox = ReportOutbox(dir, clock: () => now);
      final list = await outbox.pending();
      // Either rejected as corrupt or sanitized so failed() never throws ArgumentError.
      for (final report in list) {
        await report.failed();
      }
      expect(list, isEmpty);
    });

    test('discardAll() during keep() prevents deliver() from uploading the discarded report', () async {
      final storageGate = Completer<Directory?>();
      var posts = 0;
      final d = ReportDelivery(
        client: MockClient((_) async {
          posts++;
          return http.Response(jsonEncode({'id': 'should_not_send'}), 201);
        }),
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_test',
        storageDir: () => storageGate.future,
        clock: () => now,
        sleep: (_) async {},
      );
      addTearDown(d.dispose);

      final keeping = d.keep(_sealedReport(1));
      final discarding = d.discardAll();
      storageGate.complete(dir);
      final pending = await keeping;
      await discarding;

      final outcome = await d.deliver(_sealedReport(1), pending);
      d.release(pending);
      expect(outcome.result, isNull);
      expect(posts, 0);
      expect(dir.listSync(), isEmpty);
    });

    test('Nabrila.discardSavedReports() uses installed runtime when SdkGuard is off so loop/config.json is preserved', () async {
      final cfgFile = File('${dir.path}/loop/config.json');
      await cfgFile.parent.create(recursive: true);
      await cfgFile.writeAsString('{"sdk":{"enabled":false}}');
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        client: MockClient((_) async => http.Response('', 503)),
        storageDir: () async => dir,
      );
      Nabrila.debugSetRuntime(runtime);
      addTearDown(() {
        Nabrila.debugSetRuntime(null);
        SdkGuard.restart();
        runtime.delivery.dispose();
      });
      final pending = (await runtime.delivery.keep(_sealedReport(1)))!;
      runtime.delivery.release(pending);
      await runtime.sent.remember(
        id: 'rep_1',
        key: List<int>.filled(32, 1),
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_test',
      );

      SdkGuard.disable('remote switch: sdk.enabled is false');
      expect(NabrilaRuntime.current, isNull);
      expect(NabrilaRuntime.installed, same(runtime));

      await Nabrila.discardSavedReports();
      // Outbox reports & sent.json are gone, while loop/config.json stays intact.
      expect(await File('${dir.path}/loop/sent.json').exists(), isFalse);
      expect(
        dir.listSync().whereType<File>().where(
          (f) => f.path.endsWith('.json') || f.path.endsWith('.nbr'),
        ),
        isEmpty,
      );
      expect(await cfgFile.exists(), isTrue);
    });
  });

  group('P1 events, http_client and UI edge cases', () {
    test(
      'RecordedEvent.tap sanitizes NaN so manifest jsonEncode never crashes',
      () {
        final ev = RecordedEvent.tap(
          at: DateTime.utc(2026),
          xNorm: double.nan,
          yNorm: double.infinity,
          targetHint: null,
        );
        expect(
          () => jsonEncode(ev.toJson(DateTime.utc(2026))),
          returnsNormally,
        );
        expect(ev.fields['xNorm'], isNull);
        expect(ev.fields['yNorm'], isNull);
      },
    );

    test('NabrilaHttpClient captures request body even with capitalized Content-Type header', () async {
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        client: MockClient((_) async => http.Response('ok', 200)),
      );
      Nabrila.debugSetRuntime(runtime);
      addTearDown(() => Nabrila.debugSetRuntime(null));

      final client = NabrilaHttpClient(
        MockClient(
          (_) async => http.Response(
            '{"ok":true}',
            200,
            headers: {'content-type': 'application/json'},
          ),
        ),
        captureBodies: true,
      );
      final req =
          http.Request('POST', Uri.parse('https://api.example.com/items'))
            ..headers['Content-Type'] = 'application/json'
            ..body = '{"item":"book","password":"secret"}';
      final res = await client.send(req);
      await res.stream.drain<void>();
      final events = runtime.buffer.toJson();
      expect(
        events.single['reqBodyPreview'],
        '{"item":"book","password":"[REDACTED]"}',
      );
    });

    test(
      'NabrilaHttpClient does not attach response body after clearSession()',
      () async {
        final runtime = NabrilaRuntime(
          appKey: 'nbr_test',
          client: MockClient((_) async => http.Response('ok', 200)),
        );
        Nabrila.debugSetRuntime(runtime);
        addTearDown(() => Nabrila.debugSetRuntime(null));

        final bodyController = StreamController<List<int>>();
        final client = NabrilaHttpClient(
          MockClient.streaming(
            (_, _) async => http.StreamedResponse(
              bodyController.stream,
              200,
              headers: {'content-type': 'application/json'},
            ),
          ),
          captureBodies: true,
        );
        final res = await client.send(
          http.Request('GET', Uri.parse('https://api.example.com/me')),
        );
        final eventRef = runtime.buffer.snapshot().single;
        final reading = res.stream.bytesToString();
        bodyController.add(utf8.encode('{"secret":"userA"}'));
        // User logs out before stream finishes!
        runtime.clearSession();
        await bodyController.close();
        await reading;
        expect(eventRef.fields['resBodyPreview'], isNull);
      },
    );

    testWidgets(
      'FloatingReportButton clamps offset when window shrinks on rotation',
      (tester) async {
        tester.view.physicalSize = const Size(400, 800);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(
          MaterialApp(
            home: Stack(
              children: [FloatingReportButton(label: 'Report', onOpen: () {})],
            ),
          ),
        );
        // Drag near top in portrait.
        await tester.drag(
          find.byType(FloatingReportButton),
          const Offset(0, -550),
        );
        await tester.pump();

        // Rotate to landscape (height 300): button must stay inside viewport.
        tester.view.physicalSize = const Size(800, 300);
        await tester.pump();
        final rect = tester.getRect(find.byIcon(Icons.bug_report_outlined));
        expect(rect.top, greaterThanOrEqualTo(0));
        expect(rect.bottom, lessThanOrEqualTo(300));
      },
    );

    testWidgets(
      'NabrilaCaptureOverlay hardware back dismisses open discard dialog',
      (tester) async {
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawRect(
          const Rect.fromLTWH(0, 0, 100, 100),
          Paint()..color = _white,
        );
        final pic = recorder.endRecording();
        final image = await tester.runAsync(() => pic.toImage(100, 100));
        pic.dispose();
        addTearDown(() => image!.dispose());

        final back = FlowBack();
        addTearDown(back.dispose);
        final runtime = NabrilaRuntime(
          appKey: 'nbr_test',
          client: MockClient((_) async => http.Response('{}', 201)),
        );
        var closed = false;
        await tester.pumpWidget(
          NabrilaCaptureOverlay(
            capture: ScreenCapture(
              image: image!,
              png: Uint8List.fromList([1, 2, 3]),
              logicalSize: const Size(100, 100),
              pixelRatio: 1,
            ),
            runtime: runtime,
            strings: NabrilaStrings.forLocale(const Locale('en')),
            buildManifest: (_) => const {},
            onClose: () => closed = true,
            back: back,
          ),
        );
        // Draw a stroke on the annotation canvas so _dirty is true.
        final canvasCenter = tester.getCenter(find.byType(AnnotationCanvas));
        await tester.dragFrom(canvasCenter, const Offset(20, 20));
        await tester.pump();
        // Press back -> opens discard dialog.
        back.press();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsOneWidget);
        // Press back again -> must dismiss discard dialog (not stay stuck!).
        back.press();
        await tester.pumpAndSettle();
        expect(find.byType(AlertDialog), findsNothing);
        expect(closed, isFalse);
      },
    );
  });
}
