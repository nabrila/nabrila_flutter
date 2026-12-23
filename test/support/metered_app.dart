import 'dart:ui' show FrameTiming;

import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/performance/performance_meter.dart';
import 'package:nabrila/src/performance/phone_use.dart';
import 'package:nabrila/src/replay/replay_governor.dart';

/// A meter in a widget test, where nothing draws for real: the test says when
/// each picture reached the screen.
class MeteredApp {
  MeteredApp(this.tester);

  final WidgetTester tester;
  static const int period = 16667;

  /// The engine's clock, in microseconds, and the number of the last picture.
  int now = 5000000;
  int number = 0;
  Signals signals = const Signals();
  PhoneUse use = const PhoneUse();

  late final PerformanceMeter meter = PerformanceMeter(
    clock: () => DateTime.fromMicrosecondsSinceEpoch(now + 900000000),
    signals: () async => signals,
    use: () async => use,
    engineNow: () => now,
    frameNumber: () => ++number,
    frameTarget: () => now + period,
  );

  /// The report starts to count here.
  final DateTime origin = DateTime.fromMicrosecondsSinceEpoch(905000000);

  /// Lets [time] pass with both clocks together: the engine's and the timers'.
  Future<void> rest(Duration time) async {
    const step = Duration(milliseconds: 25);
    for (var spent = Duration.zero; spent < time; spent += step) {
      now += step.inMicroseconds;
      await tester.pump(step);
    }
  }

  /// Lets the app make a picture that takes [build] and [raster] ms, and has
  /// the engine tell its times.
  Future<void> picture({int build = 4, int raster = 5, Duration? pump}) async {
    final before = number;
    final vsync = now;
    await tester.pump(pump);
    if (number == before) return;
    now += (build + raster) * 1000;
    tell(vsync: vsync, build: build, raster: raster);
  }

  void tell({required int vsync, int build = 4, int raster = 5, int? frame}) {
    final built = vsync + build * 1000;
    final drawn = built + raster * 1000;
    tester.binding.platformDispatcher.onReportTimings!([
      FrameTiming(
        vsyncStart: vsync,
        buildStart: vsync,
        buildFinish: built,
        rasterStart: built,
        rasterFinish: drawn,
        rasterFinishWallTime: drawn,
        frameNumber: frame ?? number,
      ),
    ]);
  }

  /// [count] pictures one after another, as a list that moves.
  void moving(int count, {int build = 4}) {
    for (var i = 0; i < count; i++) {
      number++;
      tell(vsync: now, build: build);
      now += period;
    }
  }

  Map<String, Object?> get report => meter.toJson(origin)!;
  List<Map<String, Object?>> list(String key) =>
      ((report[key] ?? const <Object?>[]) as List).cast();
}
