import 'package:flutter_test/flutter_test.dart';

/// Pumps real time until [done] or 30 seconds passes. Time, not a count of
/// pumps: on a slow runner each pump takes longer, and a send that seals on
/// another isolate or waits out its quick retries (about 5 s in all) must
/// not be cut short.
Future<void> pumpUntil(WidgetTester tester, bool Function() done) async {
  await tester.runAsync(() async {
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 30) && !done()) {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await tester.pump();
  });
  await tester.pump();
}
