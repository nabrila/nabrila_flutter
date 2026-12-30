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
import 'package:nabrila/src/annotations.dart';
import 'package:nabrila/src/capture.dart';
import 'package:nabrila/src/capture_overlay.dart';
import 'package:nabrila/src/describe_step.dart';
import 'package:nabrila/src/done_step.dart';
import 'package:nabrila/src/floating_button.dart';
import 'package:nabrila/src/guard.dart';
import 'package:nabrila/src/mark_step.dart';
import 'package:nabrila/src/masking/mask_shape.dart';
import 'package:nabrila/src/runtime.dart';

import 'support/delete_dir.dart';
import 'support/open_envelope.dart';
import 'support/shot.dart';

// Whole reports, from the button to the bytes the server gets, over a screen
// whose PNG weighs too much and that keeps changing meanwhile. The engine is
// the real one: it photographs, shrinks and encodes. Only the server is not.

const _secret = Color(0xFF00FF00);
const _first = Color(0xFFFF0000);
const _second = Color(0xFF0000FF);

/// What the app shows: a secret under a mask at [top], [masks] times.
final _page = ValueNotifier<({double top, int masks, Color mark})>((
  top: 20,
  masks: 1,
  mark: _first,
));

Future<ui.Image> _noise(int width, int height) {
  final random = Random(7);
  final pixels = Uint8List(width * height * 4);
  for (var i = 0; i < pixels.length; i += 4) {
    // Greys: none looks like the secret or like a mark.
    final grey = random.nextInt(256);
    pixels[i] = grey;
    pixels[i + 1] = (grey + random.nextInt(24)).clamp(0, 255);
    pixels[i + 2] = (grey + random.nextInt(24)).clamp(0, 255);
    pixels[i + 3] = 255;
  }
  final done = Completer<ui.Image>();
  ui.decodeImageFromPixels(
    pixels,
    width,
    height,
    ui.PixelFormat.rgba8888,
    done.complete,
  );
  return done.future;
}

/// An app with the SDK on, and the reports its server got.
class _Phone {
  _Phone(this.tester);

  final WidgetTester tester;
  final List<Uint8List> posts = [];
  final Set<ui.Image> pictures = {};
  late Directory disk;
  int status = 201;

  Future<void> start() async {
    tester.view
      ..physicalSize = const Size(660, 1440)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    _page.value = (top: 20, masks: 1, mark: _first);
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (_) async => null,
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    disk = Directory.systemTemp.createTempSync('nabrila-picture-test');
    addTearDown(() => deleteDir(disk));
    final runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      storageDir: () async => disk,
      client: MockClient((request) async {
        if (request.method != 'POST') return http.Response('{}', 200);
        posts.add(request.bodyBytes);
        return http.Response(
          '{"id":"rep${posts.length}","keyCustody":"none"}',
          status,
        );
      }),
    );
    addTearDown(runtime.delivery.dispose);
    Nabrila.debugSetRuntime(runtime);
    final noise = (await tester.runAsync(() => _noise(660, 1440)))!;
    addTearDown(noise.dispose);
    await tester.pumpWidget(
      NabrilaScope(
        child: MaterialApp(
          home: Stack(
            fit: StackFit.expand,
            children: [
              RawImage(image: noise, fit: BoxFit.fill),
              ValueListenableBuilder(
                valueListenable: _page,
                builder: (_, page, _) => Stack(
                  children: [
                    Positioned(
                      right: 20,
                      top: 700,
                      child: Container(width: 60, height: 60, color: page.mark),
                    ),
                    for (var i = 0; i < page.masks; i++)
                      Positioned(
                        left: 40,
                        top: page.top + i * 150,
                        child: const NabrilaMask.solid(
                          child: SizedBox(
                            width: 200,
                            height: 100,
                            child: ColoredBox(color: _secret),
                          ),
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    ui.Image.onCreate = pictures.add;
    ui.Image.onDispose = pictures.remove;
    addTearDown(() => ui.Image.onCreate = ui.Image.onDispose = null);
  }

  T? on<T extends Widget>() {
    final found = find.byType(T, skipOffstage: false).evaluate();
    return found.isEmpty ? null : found.last.widget as T;
  }

  /// Frames until [T] shows, with [each] called before every one of them.
  Future<T> until<T extends Widget>([void Function(int frame)? each]) async {
    final clock = Stopwatch()..start();
    for (var frame = 0; on<T>() == null; frame++) {
      if (clock.elapsed > const Duration(seconds: 30)) {
        fail('no $T; errors ${SdkGuard.errors}');
      }
      each?.call(frame);
      await tester.pump(const Duration(milliseconds: 16));
      await Future<void>.delayed(const Duration(milliseconds: 2));
    }
    return on<T>()!;
  }

  void press() => on<FloatingReportButton>()!.onOpen();

  Future<ScreenCapture> open([void Function(int frame)? each]) async {
    press();
    return (await until<NabrilaCaptureOverlay>(each)).capture;
  }

  Future<void> send({List<Annotation> drawn = const []}) async {
    (await until<MarkStep>())
      ..annotations.addAll(drawn)
      ..onNext();
    (await until<DescribeStep>()).onSend();
    await tester.pump();
  }

  Future<void> close() async {
    on<NabrilaCaptureOverlay>()!.onClose();
    await tester.pump();
  }

  /// The picture of the report just sent, as the viewer opens it.
  Future<Shot> received([void Function(int frame)? each]) async {
    final link = (await until<DoneStep>(each)).link;
    final key = base64Url.decode(base64Url.normalize(link.split('#k=').last));
    final report = await openEnvelope(posts.last, key);
    expect(report.png!.length, lessThanOrEqualTo(maxPngBytes));
    final codec = await ui.instantiateImageCodec(report.png!);
    final image = (await codec.getNextFrame()).image;
    codec.dispose();
    final shot = await decodeShot(image);
    image.dispose();
    return shot;
  }

  /// Every picture made since the start is let go of.
  Future<void> empty() async {
    final clock = Stopwatch()..start();
    while (pictures.isNotEmpty && clock.elapsed < const Duration(seconds: 10)) {
      await tester.pump(const Duration(milliseconds: 16));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(pictures, isEmpty, reason: 'pictures still held');
  }
}

void main() {
  setUp(SdkGuard.restart);
  tearDown(() {
    Nabrila.debugSetRuntime(null);
    SdkGuard.restart();
  });

  /// [body] on a phone, in real time: the engine works outside of the test's
  /// own clock.
  void onPhone(String what, Future<void> Function(_Phone phone) body) =>
      testWidgets(what, (tester) async {
        final phone = _Phone(tester);
        await phone.start();
        await tester.runAsync(() => body(phone));
        await tester.pump(const Duration(seconds: 1));
      });

  onPhone('a mask that appears, moves or goes from any frame on hides its '
      'secret on the screen and in the report', (phone) async {
    for (var from = 0; from < 6; from++) {
      _page.value = (top: 20, masks: from.isEven ? 1 : 0, mark: _first);
      await phone.tester.pump();
      void change(int frame) {
        if (frame < from) return;
        _page.value = (
          top: 20 + (frame * 37 + from * 11) % 500,
          masks: frame % 4,
          mark: _second,
        );
      }

      final capture = await phone.open(change);
      final shown = await decodeShot(capture.image);
      expect(shown.find(_secret).count, 0, reason: 'shown, from $from');
      await phone.send();
      final sent = await phone.received(change);
      expect(sent.find(_secret).count, 0, reason: 'sent, from $from');
      await phone.close();
    }
    await phone.empty();
  });

  onPhone('a report closed at once leaves nothing to the next one', (
    phone,
  ) async {
    await phone.open();
    await phone.close();
    _page.value = (top: 400, masks: 2, mark: _second);
    await phone.tester.pump();
    await phone.open();
    await phone.send();
    final sent = await phone.received();
    expect(sent.find(_second).count, greaterThan(100));
    expect(sent.find(_first).count, 0, reason: 'the picture closed');
    expect(sent.find(_secret).count, 0);
    expect(phone.posts, hasLength(1));
    await phone.close();
    await phone.empty();
  });

  onPhone('two reports in a row carry each its own picture', (phone) async {
    for (final (mark, other) in [(_first, _second), (_second, _first)]) {
      _page.value = (top: 20, masks: 1, mark: mark);
      await phone.tester.pump();
      await phone.open();
      await phone.send(
        drawn: [
          const Stroke([Offset(.1, .9), Offset(.2, .95)]),
        ],
      );
      final sent = await phone.received();
      expect(sent.find(mark, tol: 8).count, greaterThan(100));
      expect(sent.find(other, tol: 8).count, 0);
      expect(sent.find(_secret).count, 0);
      await phone.close();
    }
    await phone.empty();
  });

  onPhone('a report the server refuses lets go of its picture, and keeps it '
      'on the phone only sealed', (phone) async {
    phone.status = 503;
    await phone.open();
    await phone.send();
    final clock = Stopwatch()..start();
    bool failed() => find.text('Try again').evaluate().isNotEmpty;
    while (!failed() && clock.elapsed < const Duration(seconds: 20)) {
      await phone.tester.pump(const Duration(milliseconds: 200));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
    expect(failed(), isTrue);
    final files = phone.disk
        .listSync(recursive: true)
        .whereType<File>()
        .toList();
    expect(files, isNotEmpty);
    for (final file in files) {
      expect(
        latin1.decode(file.readAsBytesSync()).contains('PNG\r\n'),
        isFalse,
        reason: 'a bare picture in ${file.path}',
      );
    }
    await phone.close();
    await phone.empty();
  });

  onPhone('a mask that cannot be painted opens no report and holds no bare '
      'picture', (phone) async {
    final bare = await _noise(40, 40);
    await expectLater(
      paintOver(
        bare,
        const [],
        1,
        paintExtra: (_) => throw StateError('no paint'),
      ),
      throwsStateError,
    );
    await phone.empty();
  });

  onPhone('the SDK turned off with a report being made or sent', (phone) async {
    await phone.open();
    await phone.send();
    SdkGuard.disable('test');
    final clock = Stopwatch()..start();
    while (phone.posts.isEmpty && clock.elapsed < const Duration(seconds: 20)) {
      await phone.tester.pump(const Duration(milliseconds: 16));
      await Future<void>.delayed(const Duration(milliseconds: 5));
    }
    expect(phone.posts, hasLength(1), reason: 'it was already sent');
    await phone.empty();
  });
}
