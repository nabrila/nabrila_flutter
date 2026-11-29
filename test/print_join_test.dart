import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/events.dart';
import 'package:nabrila/src/runtime.dart';

/// Runs [body] with every `print` going to [runtime], as `Nabrila.run` does.
void _printingTo(NabrilaRuntime runtime, void Function() body) => runZoned(
  body,
  zoneSpecification: ZoneSpecification(
    print: (self, parent, zone, line) => runtime.recordPrint(line),
  ),
);

/// Lets the current synchronous run and its microtasks finish.
Future<void> _nextRun() => Future<void>(() {});

List<Object?> _messages(NabrilaRuntime runtime) =>
    runtime.buffer.toJson().map((e) => e['message']).toList();

void main() {
  test('a JSON printed with debugPrint is one event', () {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    final body = const JsonEncoder.withIndent('  ').convert({
      'id': 42,
      'items': [
        for (var i = 0; i < 8; i++) {'sku': 'A$i', 'qty': i},
      ],
      'password': 'hunter2',
    });
    expect(body.split('\n').length, greaterThan(20));

    _printingTo(runtime, () => debugPrint(body));

    final events = runtime.buffer.toJson();
    expect(events, hasLength(1));
    expect(events.single['kind'], 'log');
    expect(events.single['level'], 'info');
    final message = events.single['message']! as String;
    expect(message.split('\n').length, body.split('\n').length);
    expect(message, contains('"sku": "A7"'));
    expect(message, isNot(contains('hunter2')), reason: 'still redacted');
  });

  test('a logger that prints line by line is one event too', () {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    _printingTo(runtime, () {
      for (final line in ['╔ Response 200', '║ {"ok": true}', '╚══════']) {
        // ignore: avoid_print
        print(line);
      }
    });
    expect(_messages(runtime), ['╔ Response 200\n║ {"ok": true}\n╚══════']);
  });

  test('two logs apart in time stay two events', () async {
    var now = DateTime.utc(2026, 11, 29, 12);
    final runtime = NabrilaRuntime(appKey: 'nbr_test', clock: () => now);
    _printingTo(runtime, () => debugPrint('loading orders\nfrom cache'));
    await _nextRun();
    now = now.add(const Duration(milliseconds: 40));
    _printingTo(runtime, () => debugPrint('orders ready'));
    expect(_messages(runtime), ['loading orders\nfrom cache', 'orders ready']);
  });

  test('lines in another run join only within the window', () async {
    var now = DateTime.utc(2026, 11, 29, 12);
    final runtime = NabrilaRuntime(appKey: 'nbr_test', clock: () => now);
    runtime.recordPrint('first');
    await _nextRun();
    now = now.add(printJoinWindow);
    runtime.recordPrint('second');
    await _nextRun();
    now = now.add(printJoinWindow + const Duration(microseconds: 1));
    runtime.recordPrint('third');
    expect(_messages(runtime), ['first\nsecond', 'third']);
  });

  test('lines of the same run join however slow they print', () {
    var now = DateTime.utc(2026, 11, 29, 12);
    final runtime = NabrilaRuntime(appKey: 'nbr_test', clock: () => now);
    runtime.recordPrint('{');
    now = now.add(const Duration(milliseconds: 5));
    runtime.recordPrint('}');
    expect(_messages(runtime), ['{\n}']);
  });

  test('a joined print stops growing at the size cap', () {
    final now = DateTime.utc(2026, 11, 29, 12);
    final runtime = NabrilaRuntime(appKey: 'nbr_test', clock: () => now);
    final line = 'x' * 999;
    for (var i = 0; i < 9; i++) {
      runtime.recordPrint(line);
    }
    final messages = _messages(runtime).cast<String>();
    expect(messages, hasLength(3));
    expect(messages.every((m) => m.length <= maxLogMessage), isTrue);
    // 4 lines of 999 plus 3 line breaks fill 3999; a fifth would not fit.
    expect(messages.first.length, 3999);
    expect(messages.join('\n'), List.filled(9, line).join('\n'));
  });

  test('a single line longer than the cap is still clipped', () {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    runtime.recordPrint('y' * (maxLogMessage + 500));
    expect(_messages(runtime).single, 'y' * maxLogMessage);
  });

  test('an event in between closes the open print', () {
    final now = DateTime.utc(2026, 11, 29, 12);
    final runtime = NabrilaRuntime(appKey: 'nbr_test', clock: () => now);
    runtime
      ..recordPrint('before the tap')
      ..recordTap(xNorm: 0.5, yNorm: 0.5, targetHint: 'Pay')
      ..recordPrint('after the tap');
    expect(runtime.buffer.toJson().map((e) => e['kind']), [
      'log',
      'tap',
      'log',
    ]);
  });

  test('stack frames left out do not split the block around them', () {
    final now = DateTime.utc(2026, 11, 29, 12);
    final runtime = NabrilaRuntime(appKey: 'nbr_test', clock: () => now);
    for (final line in [
      'Crashlytics: recording non-fatal',
      '#0      main (package:app/main.dart:10:3)',
      '#1      _rootRun (dart:async/zone.dart:1399:13)',
      'Crashlytics: report queued',
    ]) {
      runtime.recordPrint(line);
    }
    expect(_messages(runtime), [
      'Crashlytics: recording non-fatal\nCrashlytics: report queued',
    ]);
  });

  test('each line is redacted before joining', () {
    final now = DateTime.utc(2026, 11, 29, 12);
    final runtime = NabrilaRuntime(appKey: 'nbr_test', clock: () => now);
    runtime
      ..recordPrint('user: ana@example.com')
      ..recordPrint('Authorization: Bearer abc.def.ghi');
    final message = _messages(runtime).single! as String;
    expect(message, isNot(contains('ana@example.com')));
    expect(message, isNot(contains('abc.def.ghi')));
    expect(message.split('\n'), hasLength(2));
  });

  test('a snapshot taken before a join keeps what it had', () {
    final now = DateTime.utc(2026, 11, 29, 12);
    final runtime = NabrilaRuntime(appKey: 'nbr_test', clock: () => now);
    runtime.recordPrint('one');
    final snapshot = runtime.buffer.snapshot();
    runtime.recordPrint('two');
    expect(snapshot.single.fields['message'], 'one');
    expect(_messages(runtime), ['one\ntwo']);
  });

  test('clearSession closes the open print', () {
    final now = DateTime.utc(2026, 11, 29, 12);
    final runtime = NabrilaRuntime(appKey: 'nbr_test', clock: () => now);
    runtime
      ..recordPrint('ana signed in')
      ..clearSession()
      ..recordPrint('bea signed in');
    expect(_messages(runtime), ['bea signed in']);
  });
}
