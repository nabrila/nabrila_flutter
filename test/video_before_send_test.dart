import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/guard.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';
import 'package:nabrila/src/runtime.dart';

import 'support/delete_dir.dart';
import 'support/fake_jpeg.dart';
import 'support/open_envelope.dart';
import 'support/pump_until.dart';
import 'support/replay_rig.dart';

// Next to a heavy screenshot the whole video does not fit and a shorter one
// goes. It is made while the person writes what happened, so whoever sends
// does not wait for it.

final _bug = find.byIcon(Icons.bug_report_outlined);
final _start = DateTime.utc(2026, 12, 30);

void main() {
  late _Encoder encoder;
  final posts = <Uint8List>[];
  String? link;

  setUp(() {
    encoder = _Encoder();
    posts.clear();
    link = null;
  });
  tearDown(() {
    Nabrila.debugSetRuntime(null);
    SdkGuard.restart();
  });

  /// Opens the report over a screen that is all noise, whose PNG leaves no
  /// room for a video of 1.9 MB, or over a [plain] one, whose PNG does.
  Future<void> openFlow(WidgetTester tester, {bool plain = false}) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        link = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final noise = plain ? null : (await tester.runAsync(_noise))!;
    addTearDown(() => noise?.dispose());
    final dir = Directory.systemTemp.createTempSync('nabrila-video-test');
    addTearDown(() => deleteDir(dir));
    final runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      storageDir: () async => dir,
      client: MockClient((request) async {
        if (request.method != 'POST') return http.Response('', 404);
        posts.add(request.bodyBytes);
        return http.Response('{"id":"rep1","keyCustody":"none"}', 201);
      }),
    );
    addTearDown(runtime.delivery.dispose);
    runtime.replay = _FullRecorder(encoder);
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(
      NabrilaScope(
        child: MaterialApp(
          home: noise == null
              ? const ColoredBox(color: Color(0xFFFFFFFF))
              : RawImage(image: noise, fit: BoxFit.fill),
        ),
      ),
    );
    await tester.runAsync(() async => tester.tap(_bug));
    await pumpUntil(tester, () => find.text('Next').evaluate().isNotEmpty);
  }

  /// On to the note.
  Future<void> next(WidgetTester tester) async {
    await tester.tap(find.text('Next'));
    await tester.pump();
  }

  Future<void> send(WidgetTester tester) async {
    await tester.tap(find.text('Send'));
    await tester.pump();
  }

  /// How many pictures the video of the report that arrived has.
  Future<int> received(WidgetTester tester) async {
    await pumpUntil(tester, () => link != null);
    final key = base64Url.decode(base64Url.normalize(link!.split('#k=').last));
    expect(posts.single.length, lessThanOrEqualTo(2097152));
    final report = (await tester.runAsync(
      () => openEnvelope(posts.single, key),
    ))!;
    final replay = report.manifest['replay']! as Map<String, Object?>;
    expect(replay['format'], 'mp4');
    return (replay['frames']! as List).length;
  }

  /// Time for work that nobody waits for to show up.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 20; i++) {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }
  }

  testWidgets('the video that fits is made before the send, and only once', (
    tester,
  ) async {
    await openFlow(tester);
    await next(tester);
    await pumpUntil(tester, () => encoder.asked.length > 1);
    expect(encoder.asked, [8, 4]);
    await send(tester);
    expect(await received(tester), 4);
    expect(encoder.asked, [8, 4]);
  });

  testWidgets('a send meanwhile waits for the one being made', (tester) async {
    final short = encoder.hold(4);
    await openFlow(tester);
    await next(tester);
    await pumpUntil(tester, () => encoder.asked.length > 1);
    await send(tester);
    await settle(tester);
    expect(posts, isEmpty);
    short.complete(true);
    expect(await received(tester), 4);
    expect(encoder.asked, [8, 4]);
  });

  testWidgets('one that failed meanwhile is tried again by the send', (
    tester,
  ) async {
    // As when the app goes to the background, where iOS does not encode.
    encoder.hold(4).complete(false);
    await openFlow(tester);
    await next(tester);
    await pumpUntil(tester, () => encoder.asked.length > 1);
    await settle(tester);
    expect(encoder.asked, [8, 4]);
    encoder.held.clear();
    await send(tester);
    expect(await received(tester), 4);
    expect(encoder.asked, [8, 4, 4]);
  });

  testWidgets('a light screenshot leaves room for the whole video', (
    tester,
  ) async {
    await openFlow(tester, plain: true);
    await next(tester);
    await settle(tester);
    await send(tester);
    expect(await received(tester), 8);
    expect(encoder.asked, [8]);
  });

  testWidgets('a heavy screen that goes as a JPEG leaves room for the whole '
      'video', (tester) async {
    fakeScreenshotJpeg(
      tester.binding.defaultBinaryMessenger,
      (_) async => [fakeJpeg(80000)],
    );
    await openFlow(tester);
    await next(tester);
    await settle(tester);
    await send(tester);
    expect(await received(tester), 8);
    expect(encoder.asked, [8]);
  });

  testWidgets('going back to the drawing and on again makes no other', (
    tester,
  ) async {
    await openFlow(tester);
    for (var i = 0; i < 2; i++) {
      await next(tester);
      await settle(tester);
      await tester.binding.handlePopRoute();
      await tester.pump();
    }
    expect(find.text('Next'), findsOneWidget);
    expect(encoder.asked, [8, 4]);
  });

  testWidgets('whoever closes from the drawing never pays for it', (
    tester,
  ) async {
    await openFlow(tester);
    await settle(tester);
    await tester.tap(find.byTooltip('Cancel'));
    await settle(tester);
    expect(encoder.asked, [8]);
    await tester.pump(const Duration(seconds: 1));
  });

  for (final (how, leave) in <(String, Future<void> Function(WidgetTester))>[
    (
      'closing it',
      (tester) async {
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.tap(find.byTooltip('Cancel'));
      },
    ),
    ('the SDK turning off', (_) async => SdkGuard.disable('test')),
    ('the app going', (tester) => tester.pumpWidget(const SizedBox())),
  ]) {
    testWidgets('no other video is started after $how', (tester) async {
      final whole = encoder.hold(8);
      await openFlow(tester);
      await next(tester);
      await settle(tester);
      expect(encoder.asked, [8]);
      await leave(tester);
      await tester.pump();
      whole.complete(true);
      await settle(tester);
      expect(encoder.asked, [8]);
      expect(SdkGuard.errors, 0);
      await tester.pump(const Duration(seconds: 1));
    });
  }
}

/// Twice the size of the screen of the tests, so its PNG weighs over 1 MB.
Future<ui.Image> _noise() {
  final random = Random(7);
  final pixels = Uint8List(1200 * 900 * 4);
  for (var i = 0; i < pixels.length; i++) {
    pixels[i] = i % 4 == 3 ? 255 : random.nextInt(256);
  }
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    1200,
    900,
    ui.PixelFormat.rgba8888,
    done.complete,
  );
  return done.future;
}

/// A recorder with eight pictures kept, whatever the app shows.
class _FullRecorder extends ReplayRecorder {
  _FullRecorder(this.encoder) : super(codec: encoder);

  final _Encoder encoder;

  @override
  List<ReplayFrame> get frames => [
    for (var i = 0; i < 8; i++)
      ReplayFrame(
        at: _start.add(Duration(seconds: i)),
        bytes: _picture,
        width: 390,
        height: 844,
      ),
  ];

  @override
  ReplayTake? takeFor(DateTime? firstEvent) =>
      ReplayTake(frames: frames, origin: _start, codec: encoder);
}

final _picture = Uint8List(400000);

/// The whole video weighs 1.9 MB; one of fewer pictures, 100 KB each.
class _Encoder extends FakePhone {
  /// How many pictures each video asked for had.
  final List<int> asked = [];
  final Map<int, Completer<bool>> held = {};

  /// Makes the video of [pictures] wait; false makes it fail.
  Completer<bool> hold(int pictures) => held[pictures] = Completer<bool>();

  @override
  Future<Uint8List?> video(
    List<Uint8List> frames,
    List<int> times,
    int width,
    int height, {
    int bitrate = 0,
    double quality = 0,
  }) async {
    final n = frames.length;
    asked.add(n);
    if (!(await held[n]?.future ?? true)) return null;
    return Uint8List(n == 8 ? 1900000 : n * 100000);
  }
}
