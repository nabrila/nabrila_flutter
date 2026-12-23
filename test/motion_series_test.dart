// ignore_for_file: implementation_imports
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/replay/motion_series.dart';

// The rule that thins out what the phone measures. `motion.json` was worked
// out by another implementation, and the React Native SDK answers the same
// cases on both phones.

void main() {
  final fixture = jsonDecode(
    File('test/fixtures/motion.json').readAsStringSync(),
  ) as Map<String, Object?>;

  for (final raw in fixture['cases']! as List) {
    final one = raw as Map<String, Object?>;
    test(one['name']! as String, () {
      final series = MotionSeries((one['tolerance']! as List).cast<int>());
      for (final add in one['add']! as List) {
        final [t, ...values] = (add as List).cast<int>();
        series.add(t, values);
      }
      series.close();
      expect(series.toJson(one['origin']! as int), one['json']);
    });
  }

  test('whatever moves is drawn back within the tolerance', () {
    final random = math.Random(7);
    for (var round = 0; round < 200; round++) {
      const tolerance = 6;
      final series = MotionSeries(const [tolerance]);
      final seen = <int, int>{};
      var t = random.nextInt(1000);
      var at = random.nextInt(10000).toDouble();
      var speed = 0.0;
      for (var i = 0; i < 120; i++) {
        speed = speed * 0.9 + (random.nextDouble() - 0.5) * 40;
        at += speed;
        t += 1 + random.nextInt(30);
        seen[t] = at.round();
        series.add(t, [at.round()]);
      }
      series.close();
      final points = series.toJson(0);
      expect(points.length, lessThanOrEqualTo(seen.length * 2));
      for (final MapEntry(key: time, value: value) in seen.entries) {
        expect(_at(points, time), closeTo(value, tolerance + 1e-6));
      }
    }
  });
}

/// The value at [t] on the straight lines between the points of a series.
double _at(List<int> json, int t) {
  var time = json[0];
  var value = json[1];
  for (var i = 2; i < json.length; i += 2) {
    final (span, step) = (json[i], json[i + 1]);
    if (t <= time + span) return value + step * (t - time) / span;
    time += span;
    value += step;
  }
  return value.toDouble();
}
