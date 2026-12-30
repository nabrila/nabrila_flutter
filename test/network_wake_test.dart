import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nabrila/src/delivery.dart';
import 'package:nabrila/src/network_wake.dart';
import 'package:nabrila/src/outbox.dart';
import 'package:nabrila/src/report_types.dart';

// The same cases as `network-wake.test.ts` of the TypeScript core.

const _endpoint = 'https://nabrila.com';

http.Response _created() =>
    http.Response('{"id":"r${_ids++}","keyCustody":"none"}', 201);
int _ids = 0;

http.Response _offline() => throw const SocketException('no route');

http.Response Function() _refuse(int status, String error, [int? seconds]) =>
    () => http.Response(
      '{"error":"$error"}',
      status,
      headers: {if (seconds != null) 'retry-after': '$seconds'},
    );

/// What only a whole report is refused for: the API reads the envelope
/// before looking.
final _afterTheEnvelope = RegExp('app_cap|quota|plan_limit|"id"');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory dir;
  late DateTime now;
  late http.Response Function() answer;

  /// The first byte of every envelope sent: which report it was.
  late List<int> tried;

  /// Questions sent before a report (`askForRoom`), of one byte each, and
  /// whether the request being answered is one.
  late int asked;
  late bool asking;

  /// `X-Nabrila-Saved` of every request, in order.
  late List<String> marks;
  late List<ReportDelivery> open;

  setUp(() {
    dir = Directory.systemTemp.createTempSync('nabrila-wake-test');
    now = DateTime.utc(2026, 11, 26, 12);
    answer = _offline;
    tried = [];
    asked = 0;
    marks = [];
    open = [];
  });
  tearDown(() {
    for (final d in open) {
      d.dispose();
    }
    dir.deleteSync(recursive: true);
  });

  ReportOutbox outbox() => ReportOutbox(dir, clock: () => now);

  ReportDelivery delivery() {
    final d = ReportDelivery(
      client: MockClient((request) async {
        marks.add('${request.method} ${request.headers['X-Nabrila-Saved']}');
        asking = request.bodyBytes.length == 1;
        asking ? asked++ : tried.add(request.bodyBytes.first);
        final response = answer();
        return asking && _afterTheEnvelope.hasMatch(response.body)
            ? _refuse(400, 'bad_envelope')()
            : response;
      }),
      endpoint: _endpoint,
      appKey: 'nbr_test',
      storageDir: () async => dir,
      clock: () => now,
      sleep: (_) async {},
    );
    open.add(d);
    return d;
  }

  SealedReport sealed(int seed) =>
      SealedReport(envelope: Uint8List(64)..[0] = seed, key: Uint8List(32));

  /// Reports saved while the network was down, an hour of backoff behind
  /// them, all with the same `nextAt`.
  Future<void> save(int count, {List<String> endpoints = const []}) async {
    final box = outbox();
    for (var i = 0; i < count; i++) {
      final pending = await box.add(
        sealed(i),
        appKey: 'nbr_test',
        endpoint: endpoints.isEmpty ? _endpoint : endpoints[i],
      );
      await pending.failed(network: true);
      pending
        ..attempts = 8
        ..nextAt = now.add(const Duration(hours: 1));
      await box.save(pending);
      now = now.add(const Duration(milliseconds: 1));
    }
  }

  Future<List<Map<String, Object?>>> states() async => [
    for (final p in await outbox().pending()) p.toJson(),
  ];

  Future<void> edit(int index, void Function(PendingReport) change) async {
    final box = outbox();
    final pending = (await box.pending())[index];
    change(pending);
    await box.save(pending);
  }

  group('reports the network delayed', () {
    test('all go when the app is opened, long before their time', () async {
      await save(10);
      answer = _created;
      final d = delivery();
      await d.drain();
      expect(tried, isEmpty);
      await d.wake();
      expect(asked, 1);
      // The question took one of the ten requests a key has per minute.
      expect(tried, [0, 1, 2, 3, 4, 5, 6, 7, 8]);
      now = now.add(const Duration(minutes: 1));
      await d.drain();
      expect(tried, [0, 1, 2, 3, 4, 5, 6, 7, 8, 9]);
    });

    test('a report whose time has come goes without a question', () async {
      await save(1);
      await edit(0, (p) => p.nextAt = now);
      await delivery().drain();
      expect(asked, 0);
      expect(tried, [0]);
    });

    test('start and every return to the foreground wake them', () async {
      final binding = TestWidgetsFlutterBinding.instance;
      await save(1);
      final d = delivery()..start();
      await d.drain();
      expect(asked, 1);
      now = now.add(const Duration(minutes: 7));
      answer = _created;
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        binding.handleAppLifecycleStateChanged(state);
      }
      await d.drain();
      expect(asked, 2);
      expect(tried, [0]);
      expect(d.delivered.value, hasLength(1));
    });

    test('all go when one gets through on its own timer', () async {
      await save(3);
      await edit(1, (p) => p.nextAt = now);
      answer = _created;
      await delivery().drain();
      expect(tried, [1, 2, 0]);
    });

    test('all go when the tester sends another report', () async {
      await save(3);
      final d = delivery();
      await d.drain();
      answer = _created;
      await d.send(ReportShipment(), () async => sealed(9));
      await d.drain();
      expect(tried, [9, 0, 1, 2]);
    });

    test('only the outbox and its question are marked as saved', () async {
      await save(1);
      answer = () => http.Response(
        '{"id":"r1","keyCustody":"server","keyToken":"tok"}',
        asking || marks.last.startsWith('POST') ? 201 : 204,
      );
      final d = delivery();
      await d.send(ReportShipment(), () async => sealed(9));
      await d.drain();
      expect(marks, ['POST null', 'PUT null', 'POST 1', 'PUT null']);
      await save(1);
      marks.clear();
      answer = _offline;
      await delivery().wake();
      expect(marks, ['POST 1']);
    });

    test('a report that reaches another server does not wake them', () async {
      await save(2, endpoints: [_endpoint, 'https://other.test']);
      await edit(0, (p) => p.nextAt = now);
      answer = _created;
      await delivery().drain();
      expect(tried, [0]);
    });

    test('still no network: one byte, no report, same backoff', () async {
      await save(3);
      final before = await states();
      await delivery().wake();
      expect(asked, 1);
      expect(tried, isEmpty);
      expect(await states(), before);
    });

    test('opening the app every 10 seconds asks once per floor', () async {
      await save(1);
      final d = delivery();
      for (var s = 0; s < 1800; s += 10) {
        await d.wake();
        now = now.add(const Duration(seconds: 10));
      }
      // 30 minutes, a floor of 5 minutes plus or minus 20 %.
      expect(asked, inInclusiveRange(5, 8));
      expect(tried, isEmpty);
    });

    test('a wake the floor holds back goes when the floor ends', () async {
      await save(1);
      final d = delivery();
      final waits = <Duration>[];
      await runZoned(
        () async {
          await d.wake();
          now = now.add(const Duration(minutes: 1));
          waits.clear();
          await d.wake();
        },
        zoneSpecification: ZoneSpecification(
          createTimer: (self, parent, zone, wait, run) {
            waits.add(wait);
            return parent.createTimer(zone, wait, run);
          },
        ),
      );
      expect(waits.last.inSeconds, inInclusiveRange(3 * 60, 5 * 60));
      answer = _created;
      now = now.add(waits.last);
      await d.drain();
      expect(asked, 2);
      expect(tried, [0]);
    });

    test('a report that never fits does not block the others', () async {
      await save(3);
      answer = () => !asking && tried.last == 0 ? _offline() : _created();
      final d = delivery();
      await d.wake();
      now = now.add(NetworkWake.floor * 1.2);
      await d.wake();
      expect(tried, [0, 1, 2, 0]);
    });

    test('a clock set back ends the floor', () async {
      await save(1);
      final d = delivery();
      await d.wake();
      now = now.subtract(const Duration(minutes: 10));
      await d.wake();
      expect(asked, 2);
    });

    test('a login page of a hotel is not room: no report goes', () async {
      await save(2);
      answer = () => http.Response('<html>Log in</html>', 200);
      await delivery().wake();
      expect(asked, 1);
      expect(tried, isEmpty);
    });

    test('a key the server no longer knows: the report hears it', () async {
      await save(1);
      answer = _refuse(401, 'invalid_key');
      await delivery().wake();
      expect(tried, [0]);
      expect(await states(), isEmpty);
    });
  });

  group('a key over its limit', () {
    final full = _refuse(429, 'rate_limited', 60);
    // Longer than any floor after a refusal: 5 minutes times 3 plus 20 %.
    const floor = Duration(minutes: 18);

    test('a refused question sends nothing; they go by themselves', () async {
      await save(3);
      answer = full;
      final d = delivery();
      await d.wake();
      expect(asked, 1);
      expect(tried, isEmpty);
      answer = _created;
      now = now.add(floor);
      await d.drain();
      expect(tried, [1, 2, 0]);
    });

    test('a refused report waits for the floor, and then asks', () async {
      await save(1);
      await edit(0, (p) => p.nextAt = now);
      final before = (await states()).single;
      answer = full;
      final d = delivery();
      await d.drain();
      expect(asked, 0);
      expect(tried, [0]);
      final after = (await states()).single;
      final wait = DateTime.parse('${after['nextAt']}').difference(now);
      expect(wait.inSeconds, inInclusiveRange(4 * 60, floor.inSeconds));
      expect(after, {
        ...before,
        'nextAt': after['nextAt'],
        'askedUntil': after['nextAt'],
      });
      for (var i = 0; i < 3; i++) {
        now = now.add(floor);
        await d.drain();
      }
      expect(asked, 3);
      expect(tried, [0]);
      answer = _created;
      now = now.add(floor);
      await d.drain();
      expect(tried, [0, 0]);
    });

    test('a firewall that stops only the question keeps nothing', () async {
      await save(1);
      await edit(0, (p) => p.nextAt = now);
      answer = full;
      final d = delivery();
      await d.drain();
      answer = () => asking ? http.Response('Blocked', 403) : _created();
      for (var i = 0; i < 2; i++) {
        now = now.add(const Duration(minutes: 80));
        await d.drain();
      }
      expect(asked, 1);
      expect(tried, [0, 0]);
    });
  });

  group('a wait the server asked for', () {
    for (final (error, status, seconds) in [
      ('rate_limited', 429, 60),
      ('app_cap', 429, 3600),
      ('quota', 429, 86400),
      ('plan_limit', 403, 86400),
      ('unavailable', 503, 30),
    ]) {
      test('$error is not cut short by opening the app', () async {
        await save(1);
        final plan = error == 'quota' || error == 'plan_limit';
        await (await outbox().pending()).single.failed(
          retryAfter: Duration(seconds: seconds),
          waitsForPlan: plan,
        );
        expect((await states()).single, isNot(contains('waitsForNetwork')));
        answer = _refuse(status, error);
        await delivery().wake();
        await delivery().wake();
        expect(tried, isEmpty);
      });
    }

    test('a refusal stops the wake and survives a restart', () async {
      await save(3);
      final before = (await states()).first;
      answer = _refuse(429, 'rate_limited', 600);
      await delivery().wake();
      expect(asked, 1);
      expect(tried, isEmpty);
      expect((await states()).first, {
        ...before,
        'askedUntil': now.add(const Duration(minutes: 10)).toIso8601String(),
      });
      // The system ends the app; the next start leaves that report alone and
      // tries another.
      answer = _offline;
      await delivery().wake();
      expect((await states())[1], isNot(contains('askedUntil')));
      expect(asked, 2);
      expect(tried, isEmpty);
      now = now.add(const Duration(minutes: 10));
      answer = _created;
      await delivery().wake();
      expect(tried, [0, 1, 2]);
    });

    test('survives a try without network in between', () async {
      await save(1);
      final pending = (await outbox().pending()).single;
      await pending.failed(retryAfter: const Duration(hours: 1));
      await pending.failed(network: true);
      await delivery().wake();
      expect(tried, isEmpty);
      now = now.add(const Duration(hours: 1));
      expect(pending.mayGoEarly(now), isTrue);
    });

    test('a wait longer than the backoff moves the next attempt', () async {
      await save(1);
      await edit(0, (p) => p.nextAt = now.add(const Duration(minutes: 1)));
      answer = _refuse(429, 'app_cap', 3600);
      await delivery().wake();
      expect(
        (await outbox().pending()).single.nextAt,
        now.add(const Duration(hours: 1)),
      );
    });

    test('a plan that refuses one holds the others back', () async {
      await save(3);
      answer = _refuse(429, 'quota', 86400);
      await delivery().wake();
      await delivery().wake();
      expect(tried, [0]);
    });
  });

  group('other versions, and a wake cut in the middle', () {
    test('an entry without a reason waits for its own time', () async {
      await save(2);
      final files = dir.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.json'),
      );
      for (final (i, file) in files.indexed) {
        final json = jsonDecode(file.readAsStringSync()) as Map;
        if (i == 0) {
          json.remove('waitsForNetwork');
        } else {
          json['askedUntil'] = 'garbled';
        }
        file.writeAsStringSync(jsonEncode(json));
      }
      answer = _created;
      final d = delivery();
      await d.wake();
      expect(tried, isEmpty);
      now = now.add(const Duration(minutes: 80));
      await d.drain();
      expect(tried, [0, 1]);
    });

    for (final discard in [false, true]) {
      for (final question in [false, true]) {
        final when = question ? 'question' : 'report';
        test('${discard ? 'discard' : 'dispose'} during the $when', () async {
          await save(3);
          final d = delivery();
          answer = () {
            if (asking == question) {
              discard ? unawaited(d.discardAll()) : d.dispose();
            }
            return _created();
          };
          await d.wake();
          expect(tried, question ? isEmpty : [0]);
        });
      }
    }

    test(
      'the connection drops in the middle: the rest keeps its backoff',
      () async {
        await save(4);
        final before = (await states()).last;
        answer = () => tried.length > 2 ? _offline() : _created();
        await delivery().wake();
        expect(tried, [0, 1, 2]);
        expect((await states()).last, before);
      },
    );
  });
}
