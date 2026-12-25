import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/replay/replay_codec.dart';
import 'package:nabrila/src/replay/replay_governor.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';
import 'package:nabrila/src/runtime.dart';

const Duration frame = Duration(milliseconds: 16);

/// An app inside a real `NabrilaScope` that records its replay, to compare
/// what the report says with what was on screen.
class ReplayRig {
  ReplayRig(this.tester);

  final WidgetTester tester;
  late ReplayRecorder recorder;
  late NabrilaRuntime runtime;

  /// When the app was up and recording: every time below counts from here.
  late DateTime start;

  int get now => tester.binding.clock.now().difference(start).inMilliseconds;

  /// How long the app has been making the frame of this moment: no time goes
  /// by while a test makes one.
  Duration busy = Duration.zero;

  /// Shows [home] in a `MaterialApp`, or [app] as it is, and waits until the
  /// recorder runs.
  Future<void> open(
    Widget? home, {
    Widget? app,
    TargetPlatform platform = TargetPlatform.iOS,
    FakePhone? phone,
    http.Client? client,
  }) async {
    DateTime clock() => tester.binding.clock.now().add(busy);
    final disk = Directory.systemTemp.createTempSync('nabrila-replay-test');
    addTearDown(() => disk.deleteSync(recursive: true));
    runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      clock: clock,
      storageDir: () async => disk,
      client: client ?? MockClient((_) async => http.Response('', 404)),
    );
    runtime.replay = recorder = ReplayRecorder(
      codec: phone ?? FakePhone(),
      clock: clock,
      touches: runtime.touches,
    );
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(
      NabrilaScope(
        child:
            app ??
            MaterialApp(
              theme: ThemeData(platform: platform),
              home: home,
            ),
      ),
    );
    await real();
    // The recorder starts once the native side answered.
    for (var i = 0; i < 12; i++) {
      await tester.pump(const Duration(milliseconds: 100));
      await real();
    }
    start = clock();
  }

  /// Frames of 16 ms while [during] looks at each.
  Future<void> play(int ms, [void Function()? during]) async {
    for (var t = 0; t < ms; t += frame.inMilliseconds) {
      await tester.pump(frame);
      await real(2);
      during?.call();
    }
  }

  /// Lets the engine's own work (copying and encoding a picture) finish.
  Future<void> real([int ms = 20]) =>
      tester.runAsync(() => Future<void>.delayed(Duration(milliseconds: ms)));

  /// A finger that goes [by] in steps of one frame, and up.
  Future<void> drag(Offset from, Offset by, {int steps = 12}) async {
    final finger = await tester.startGesture(from);
    for (var i = 0; i < steps; i++) {
      await finger.moveBy(by / steps.toDouble());
      await play(16);
    }
    // Still for a while, so the list does not fly.
    await play(120);
    await finger.up();
    await play(16);
  }

  Map<String, Object?>? motion() => recorder.motion.toJson(start, from: start);

  List<Map<String, Object?>> scrolls() => _kind('scrolls').cast();
  List<Map<String, Object?>> moves() => _kind('moves').cast();
  List<List<int>> touches() => _kind('touches').cast();

  List<Object?> _kind(String name) =>
      (motion()?[name] as List<Object?>?) ?? const [];

  /// When each picture was taken.
  List<int> pictures() => [
    for (final f in recorder.frames)
      if (!f.at.isBefore(start)) f.at.difference(start).inMilliseconds,
  ];

  List<Map<String, Object?>> taps() => [
    for (final event in runtime.buffer.snapshot())
      if (event.kind == 'tap') event.fields,
  ];

  NavigatorState navigator() =>
      tester.state<NavigatorState>(find.byType(Navigator).first);
}

/// The points of a series of [width] values, each with its whole time and
/// values: `[t, v0, …]`.
List<List<int>> pointsOf(Object? json, int width) {
  final flat = (json! as List).cast<int>();
  final step = width + 1;
  final sum = List.filled(step, 0);
  return [
    for (var at = 0; at < flat.length; at += step)
      List.of([for (var i = 0; i < step; i++) sum[i] += flat[at + i]]),
  ];
}

/// Value number [i] at [t] on the straight lines between the points of a
/// series of [width] values, as the viewer reads it.
double valueAt(Object? json, int width, int i, int t) {
  final points = pointsOf(json, width);
  if (t <= points.first[0]) return points.first[i + 1].toDouble();
  for (var p = 1; p < points.length; p++) {
    final (a, b) = (points[p - 1], points[p]);
    if (t > b[0]) continue;
    return a[i + 1] + (b[i + 1] - a[i + 1]) * (t - a[0]) / (b[0] - a[0]);
  }
  return points.last[i + 1].toDouble();
}

/// Rows of 60 points that scroll.
Widget rows(String name, {ScrollController? controller, Axis? axis}) =>
    ListView.builder(
      controller: controller,
      scrollDirection: axis ?? Axis.vertical,
      itemExtent: 60,
      itemCount: 400,
      itemBuilder: (_, i) => Text('$name $i'),
    );

/// A phone that encodes at once; every picture is told apart by its bytes.
class FakePhone extends ReplayCodec {
  FakePhone({this.records = true, this.state = const Signals()});

  /// Whether it has what the replay needs.
  final bool records;

  /// How the phone says it is doing.
  final Signals state;
  int _made = 0;

  @override
  Future<bool> supported() async => records;

  @override
  Future<Signals> signals() async => state;

  @override
  Future<Uint8List?> jpeg(
    Uint8List rgba,
    int width,
    int height, {
    int quality = 60,
  }) async => Uint8List.fromList([++_made >> 8, _made & 255, 1, 2, 3]);

  @override
  Future<Uint8List?> video(
    List<Uint8List> frames,
    List<int> times,
    int width,
    int height, {
    int bitrate = 0,
    double quality = 0,
  }) async => null;
}

/// A phone whose pictures are the same when what they show is, as a real
/// encoder does.
class LookingPhone extends FakePhone {
  /// How many pictures it was given.
  int looked = 0;

  @override
  Future<Uint8List?> jpeg(
    Uint8List rgba,
    int width,
    int height, {
    int quality = 60,
  }) async {
    looked++;
    return Uint8List(4)..buffer.asByteData().setInt32(0, Object.hashAll(rgba));
  }
}

/// Keeps every picture as it is handed over, to look at it.
class Album extends FakePhone {
  final List<({Uint8List pixels, int width})> pages = [];

  @override
  Future<Uint8List?> jpeg(
    Uint8List rgba,
    int width,
    int height, {
    int quality = 60,
  }) {
    pages.add((pixels: Uint8List.fromList(rgba), width: width));
    return super.jpeg(rgba, width, height, quality: quality);
  }
}
