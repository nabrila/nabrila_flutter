import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/delivery.dart' show defaultStorageDir;
import 'package:nabrila/src/events.dart';
import 'package:nabrila/src/events_store.dart';
import 'package:nabrila/src/guard.dart';
import 'package:nabrila/src/runtime.dart';

// T-53: the last events go to disk when the app goes to the background and
// come back at the next start, so the next report carries them.

RecordedEvent _log(DateTime at, String message) =>
    RecordedEvent.log(at: at, level: 'info', message: message);

void main() {
  late Directory dir;
  var now = DateTime.utc(2026, 12, 2, 12);

  setUp(() {
    SdkGuard.restart();
    now = DateTime.utc(2026, 12, 2, 12);
    dir = Directory.systemTemp.createTempSync('nabrila-events-test');
  });
  tearDown(() {
    Nabrila.debugSetRuntime(null);
    dir.deleteSync(recursive: true);
  });

  EventsStore store() => EventsStore(() async => dir, clock: () => now);
  File file() => File('${dir.path}/session/events.json');

  group('the store', () {
    test('events written come back in order, with their time', () async {
      final events = [
        _log(now.subtract(const Duration(seconds: 3)), 'first'),
        RecordedEvent.tap(at: now, xNorm: .5, yNorm: .25, targetHint: 'Pay'),
        RecordedEvent.navigation(
          at: now,
          action: 'push',
          fromRoute: '/a',
          toRoute: '/b',
        ),
        RecordedEvent.http(
          at: now,
          method: 'GET',
          sanitizedUrl: 'https://x.test/a',
          statusCode: 500,
          durationMs: 12,
          resHeaders: {'x': 'y'},
        ),
      ];
      await store().save(events);
      final back = await store().load();
      expect(back.map((e) => e.kind), ['log', 'tap', 'navigation', 'http']);
      expect(back.first.at, events.first.at);
      expect(back[1].fields['targetHint'], 'Pay');
      expect(back[3].fields['resHeaders'], {'x': 'y'});
      expect(back[3].fields['statusCode'], 500);
    });

    test('at most the newest events of the cap are kept', () async {
      final many = [
        for (var i = 0; i < maxEvents + 40; i++) _log(now, 'line $i'),
      ];
      await store().save(many);
      final back = await store().load();
      expect(back, hasLength(maxEvents));
      expect(back.first.fields['message'], 'line 40');
      expect(back.last.fields['message'], 'line ${maxEvents + 39}');
    });

    test('a trace older than a day is not restored', () async {
      await store().save([_log(now, 'old')]);
      now = now.add(EventsStore.maxAge + const Duration(minutes: 1));
      expect(await store().load(), isEmpty);
    });

    test('a broken file restores nothing and never throws', () async {
      file()
        ..createSync(recursive: true)
        ..writeAsStringSync('{"events": [1, "x", {"kind": "tap"}');
      expect(await store().load(), isEmpty);
      file().writeAsStringSync(
        jsonEncode({
          'savedAt': now.toIso8601String(),
          'events': [
            1,
            {'kind': 'boom', 'at': now.toIso8601String(), 'fields': {}},
            _log(now, 'good').toStored(),
          ],
        }),
      );
      final back = await store().load();
      expect(back.single.fields['message'], 'good');
    });

    test('delete removes the file and stops a save on its way', () async {
      final s = store();
      await s.save([_log(now, 'a')]);
      expect(file().existsSync(), isTrue);
      final saving = s.save([_log(now, 'b')]);
      final deleting = s.delete();
      await Future.wait([saving, deleting]);
      expect(file().existsSync(), isFalse);
    });
  });

  group('the runtime', () {
    NabrilaRuntime runtime() =>
        NabrilaRuntime(appKey: 'nbr_test', storageDir: () async => dir);

    test('events are written once, and only when something is new', () async {
      final r = runtime();
      r.recordLog('info', 'before the background');
      await r.persistEvents();
      expect(file().existsSync(), isTrue);
      final stamp = file().lastModifiedSync();
      file().deleteSync();
      await r.persistEvents();
      expect(
        file().existsSync(),
        isFalse,
        reason: 'nothing new: not rewritten',
      );
      r.recordLog('info', 'something new');
      await r.persistEvents();
      expect(file().existsSync(), isTrue);
      expect(stamp, isNotNull);
    });

    test('the next start restores them before the new ones', () async {
      final first = runtime()
        ..recordLog('info', 'last thing before the kill')
        ..recordTap(xNorm: .1, yNorm: .2, targetHint: 'Pay');
      await first.persistEvents();

      final second = runtime()..recordLog('info', 'new run');
      await second.restoreEvents();
      final messages = second.buffer.toJson();
      expect(messages.map((e) => e['kind']), ['log', 'tap', 'log']);
      expect(messages.first['message'], 'last thing before the kill');
      expect(messages.last['message'], 'new run');
    });

    test('what is restored keeps the cap', () async {
      final first = runtime();
      for (var i = 0; i < maxEvents; i++) {
        first.recordLog('info', 'old $i');
      }
      await first.persistEvents();
      final second = runtime();
      for (var i = 0; i < 20; i++) {
        second.recordLog('info', 'new $i');
      }
      await second.restoreEvents();
      expect(second.buffer.length, maxEvents);
      expect(second.buffer.last!.fields['message'], 'new 19');
    });

    test('what is stored is already redacted', () async {
      final r = runtime()
        ..recordLog('error', 'failed with token=sk_live_abcdef123456 here')
        ..recordHttp(
          method: 'GET',
          url: Uri.parse('https://x.test/pay?token=supersecret'),
          statusCode: 200,
          duration: const Duration(milliseconds: 5),
        );
      await r.persistEvents();
      final text = file().readAsStringSync();
      expect(text, isNot(contains('sk_live_abcdef123456')));
      expect(text, isNot(contains('supersecret')));
    });

    test(
      'clearSession deletes the file and drops a restore on its way',
      () async {
        final first = runtime()..recordLog('info', 'person A');
        await first.persistEvents();
        expect(file().existsSync(), isTrue);

        final second = runtime();
        final restoring = second.restoreEvents();
        second.clearSession();
        await restoring;
        expect(
          second.buffer.length,
          0,
          reason: 'person A never reaches person B',
        );
        await Future<void>.delayed(const Duration(milliseconds: 200));
        expect(file().existsSync(), isFalse);
      },
    );

    test('Nabrila.clearSession deletes the file', () async {
      final r = runtime()..recordLog('info', 'x');
      await r.persistEvents();
      Nabrila.debugSetRuntime(r);
      Nabrila.clearSession();
      await Future<void>.delayed(const Duration(milliseconds: 200));
      expect(file().existsSync(), isFalse);
    });

    test('a build with enabled false deletes the file', () async {
      // Where the SDK keeps its files when there is no native side.
      final base = (await defaultStorageDir())!;
      final saved = File('${base.path}/session/events.json');
      saved
        ..createSync(recursive: true)
        ..writeAsStringSync('{}');
      Nabrila.run(appKey: 'nbr_x', enabled: false, app: () {});
      for (var i = 0; i < 40 && saved.existsSync(); i++) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      expect(saved.existsSync(), isFalse);
    });
  });

  group('the scope', () {
    testWidgets('going to the background writes them; a start restores them', (
      tester,
    ) async {
      final r = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: () async => dir,
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      Nabrila.debugSetRuntime(r);
      addTearDown(r.delivery.dispose);
      await tester.pumpWidget(
        const NabrilaScope(
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Text('app'),
          ),
        ),
      );
      r.recordLog('info', 'before leaving');

      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      await tester.runAsync(() async {
        for (var i = 0; i < 60 && !file().existsSync(); i++) {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      expect(file().existsSync(), isTrue);
      expect(file().readAsStringSync(), contains('before leaving'));

      // The next start: the phone comes back first.
      for (final state in [
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      final next = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: () async => dir,
        client: MockClient((_) async => http.Response('{}', 200)),
      );
      Nabrila.debugSetRuntime(next);
      addTearDown(next.delivery.dispose);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(
        const NabrilaScope(
          child: Directionality(
            textDirection: TextDirection.ltr,
            child: Text('app'),
          ),
        ),
      );
      await tester.runAsync(() async {
        for (var i = 0; i < 60 && next.buffer.length == 0; i++) {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      expect(
        next.buffer.toJson().map((e) => e['message']),
        contains('before leaving'),
      );
    });
  });
}
