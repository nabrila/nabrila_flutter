import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nabrila/src/delivery.dart';
import 'package:nabrila/src/envelope.dart';
import 'package:nabrila/src/events.dart';
import 'package:nabrila/src/phone_class.dart';
import 'package:nabrila/src/redaction.dart';
import 'package:nabrila/src/remote_config.dart';
import 'package:nabrila/src/replay/pace_log.dart';
import 'package:nabrila/src/replay/replay_codec.dart';
import 'package:nabrila/src/replay/replay_governor.dart';
import 'package:nabrila/src/replay/replay_recorder.dart';
import 'package:nabrila/src/uploader.dart';

class _StubCodec extends ReplayCodec {
  _StubCodec(this.handler);
  final Future<Uint8List?> Function(List<Uint8List>, List<int>, int, int)
  handler;

  @override
  Future<Uint8List?> video(
    List<Uint8List> frames,
    List<int> times,
    int width,
    int height, {
    int bitrate = 40000,
    double quality = 0.5,
  }) => handler(frames, times, width, height);
}

void main() {
  final fixture = jsonDecode(
    File('test/fixtures/parity.json').readAsStringSync(),
  ) as Map<String, dynamic>;

  group('shared parity.json vectors', () {
    test('clip matches Core JS on boundaries, surrogates and negative max', () {
      for (final raw
          in (fixture['clip'] as List).cast<Map<String, dynamic>>()) {
        expect(
          clip(raw['in'] as String, raw['max'] as int),
          raw['out'],
          reason: '${raw['in']} max=${raw['max']}',
        );
      }
    });

    test('uploadFailures match Core JS and engine Retry-After rules', () async {
      final block = fixture['uploadFailures'] as Map<String, dynamic>;
      final now = DateTime.parse(block['now'] as String);
      final sealed = SealedReport(
        envelope: Uint8List.fromList([1, 2, 3]),
        key: Uint8List(32),
      );
      for (final raw in (block['cases'] as List).cast<Map<String, dynamic>>()) {
        final headers = (raw['headers'] as Map<String, dynamic>).map(
          (k, v) => MapEntry(k, v as String),
        );
        UploadException? caught;
        try {
          await uploadReport(
            client: MockClient(
              (_) async => http.Response(
                raw['body'] as String,
                raw['status'] as int,
                headers: headers,
              ),
            ),
            endpoint: 'https://nabrila.com',
            appKey: 'nbr_test',
            sealed: sealed,
            clock: () => now,
          );
        } on UploadException catch (e) {
          caught = e;
        }
        expect(caught, isNotNull, reason: raw['name'] as String);
        expect(
          caught!.failure.name,
          raw['failure'],
          reason: raw['name'] as String,
        );
        expect(
          caught.permanent,
          raw['permanent'],
          reason: raw['name'] as String,
        );
        expect(
          caught.retryable,
          !(raw['permanent'] as bool),
          reason: raw['name'] as String,
        );
        expect(
          caught.waitsForPlan,
          raw['waitsForPlan'],
          reason: raw['name'] as String,
        );
        final expectedMs = raw['retryAfterMs'] as int?;
        expect(
          caught.retryAfter?.inMilliseconds,
          expectedMs,
          reason: raw['name'] as String,
        );
      }
    });

    test(
      'tapNormalization matches Core JS and prevents half-null coordinates',
      () {
        for (final raw
            in (fixture['tapNormalization'] as List)
                .cast<Map<String, dynamic>>()) {
          final tap = RecordedEvent.tap(
            at: DateTime.utc(2026),
            xNorm: (raw['xNorm'] as num?)?.toDouble(),
            yNorm: (raw['yNorm'] as num?)?.toDouble(),
            targetHint: 'PIN',
          );
          expect(tap.fields['xNorm'], (raw['expectX'] as num?)?.toDouble());
          expect(tap.fields['yNorm'], (raw['expectY'] as num?)?.toDouble());
        }
        final nanTap = RecordedEvent.tap(
          at: DateTime.utc(2026),
          xNorm: 0.5,
          yNorm: double.nan,
          targetHint: 'PIN',
        );
        expect(nanTap.fields['xNorm'], isNull);
        expect(nanTap.fields['yNorm'], isNull);

        final negBuf = EventBuffer(capacity: -1);
        negBuf.add(nanTap);
        expect(negBuf.length, 0);
      },
    );

    test('matchesDevice matches Core JS without ReDoS', () {
      for (final raw
          in (fixture['matchesDevice'] as List).cast<Map<String, dynamic>>()) {
        final sw = Stopwatch()..start();
        expect(
          matchesDevice(raw['pattern'] as String, raw['model'] as String),
          raw['out'],
          reason: '${raw['pattern']} vs ${raw['model']}',
        );
        expect(sw.elapsedMilliseconds, lessThan(200));
      }
    });

    Signals signals(Object? raw) => raw is! Map<String, dynamic>
        ? const Signals()
        : Signals(
            lowMemory: raw['lowMemory'] as bool,
            powerSave: raw['powerSave'] as bool,
            thermal: raw['thermal'] as int,
            freeDiskBytes: raw['freeDiskBytes'] as int?,
          );

    Pace? pace(Object? raw) => raw is! Map<String, dynamic>
        ? null
        : Pace(raw['step'] as int, raw['patience'] as int);

    test('PaceLog matches Kotlin and Swift vectors', () {
      DateTime at(Object? ms) =>
          DateTime.fromMillisecondsSinceEpoch(ms! as int, isUtc: true);
      for (final raw
          in (fixture['replayPace'] as List).cast<Map<String, dynamic>>()) {
        final log = PaceLog();
        for (final change
            in (raw['changes'] as List).cast<Map<String, dynamic>>()) {
          final why = change['why'] as String?;
          log.note(
            at(change['atMs']),
            ReplayMode(
              (change['scale'] as num).toDouble(),
              change['intervalMs'] as int,
              paused: change['paused'] as bool,
              videoAllowed: true,
              why: why == null ? null : PaceReason.values.byName(why),
              tookMs: change['tookMs'] as int?,
            ),
          );
        }
        expect(
          log.toJson(
            at(raw['originMs']),
            from: at(raw['fromMs']),
            until: at(raw['untilMs']),
          ),
          raw['expect'],
          reason: raw['name'] as String,
        );
      }
    });

    test('ReplayGovernor matches Kotlin and Swift vectors', () {
      for (final raw
          in (fixture['replayGovernor'] as List).cast<Map<String, dynamic>>()) {
        final gov = ReplayGovernor(
          baseIntervalMs: raw['baseIntervalMs'] as int,
        );
        gov.begin(
          PhoneClass.values.byName(raw['phone'] as String),
          pace(raw['last']),
        );
        for (final capture
            in (raw['captures'] as List).cast<Map<String, dynamic>>()) {
          for (var i = 0; i < (capture['times'] as int); i++) {
            final full = gov.mode(const Signals()).scale == 1;
            gov.captured(
              (full ? capture['fullMs'] ?? capture['ms'] : capture['ms'])
                  as num,
              signals(raw['during']),
            );
          }
        }
        final mode = gov.mode(signals(raw['signals']));
        final exp = raw['expect'] as Map<String, dynamic>;
        expect(mode.why?.name, exp['why'], reason: raw['name'] as String);
        expect(mode.tookMs, exp['tookMs'], reason: raw['name'] as String);
        expect(gov.pace, pace(exp['pace']), reason: raw['name'] as String);
        expect(
          mode.scale,
          (exp['scale'] as num).toDouble(),
          reason: raw['name'] as String,
        );
        expect(
          mode.intervalMs,
          exp['intervalMs'],
          reason: raw['name'] as String,
        );
        expect(mode.paused, exp['paused'], reason: raw['name'] as String);
        expect(
          mode.videoAllowed,
          exp['videoAllowed'],
          reason: raw['name'] as String,
        );
      }
    });

    test('ReplayPacker helpers match Kotlin and Swift vectors', () async {
      final packer = fixture['replayPacker'] as Map<String, dynamic>;
      for (final raw
          in (packer['videoTimes'] as List).cast<Map<String, dynamic>>()) {
        final frames = [
          for (final ms in (raw['atMs'] as List).cast<int>())
            ReplayFrame(
              at: DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true),
              bytes: Uint8List(10),
              width: 100,
              height: 200,
              format: 'jpeg',
            ),
        ];
        expect(videoTimes(frames), raw['expect']);
      }
      for (final raw
          in (packer['framesWithin'] as List).cast<Map<String, dynamic>>()) {
        final frames = [
          for (final size in (raw['sizes'] as List).cast<int>())
            ReplayFrame(
              at: DateTime.utc(2026),
              bytes: Uint8List(size),
              width: 100,
              height: 200,
              format: 'jpeg',
            ),
        ];
        expect(
          framesWithin(frames, raw['budget'] as int).length,
          raw['expectCount'],
        );
      }
      // Rejects zero/negative dimensions, throwing codecs and empty video bytes like Kotlin/Swift.
      var codecCalls = 0;
      final badTake = ReplayTake(
        frames: [
          ReplayFrame(
            at: DateTime.utc(2026),
            bytes: Uint8List(10),
            width: 540,
            height: 960,
            format: 'jpeg',
          ),
          ReplayFrame(
            at: DateTime.utc(2026, 1, 1, 0, 0, 1),
            bytes: Uint8List(10),
            width: 0,
            height: 960,
            format: 'jpeg',
          ),
        ],
        origin: DateTime.utc(2026),
        codec: _StubCodec((_, _, _, _) async {
          codecCalls++;
          return Uint8List(4);
        }),
      );
      expect(await badTake.video(), isNull);
      expect(codecCalls, 0);

      final validFrames = [
        ReplayFrame(
          at: DateTime.utc(2026),
          bytes: Uint8List(10),
          width: 540,
          height: 960,
          format: 'jpeg',
        ),
        ReplayFrame(
          at: DateTime.utc(2026, 1, 1, 0, 0, 1),
          bytes: Uint8List(10),
          width: 540,
          height: 960,
          format: 'jpeg',
        ),
      ];
      final throwingTake = ReplayTake(
        frames: validFrames,
        origin: DateTime.utc(2026),
        codec: _StubCodec((_, _, _, _) => Future.error(StateError('boom'))),
      );
      expect(await throwingTake.video(), isNull);

      final emptyTake = ReplayTake(
        frames: validFrames,
        origin: DateTime.utc(2026),
        codec: _StubCodec((_, _, _, _) async => Uint8List(0)),
      );
      expect(await emptyTake.video(), isNull);
    });
  });

  group('cross-platform audit regressions', () {
    test(
      'adversarial ReDoS inputs finish quickly in redactText and sanitizeBody',
      () {
        final bombs = [
          'a' * 200000,
          'a@${'1.' * 50000}1',
          'eyJ${'a' * 200000}',
          "${'a' * 64}='${'x' * 100000}",
          '${'a' * 64}="${'x' * 100000}',
          '{"${'a' * 100000}',
        ];
        for (final input in bombs) {
          final sw = Stopwatch()..start();
          redactText(input);
          sanitizeBody(input);
          expect(sw.elapsedMilliseconds, lessThan(1500));
        }
      },
    );

    test('RecordedEvent.fromStored validates fields and re-applies caps like Core JS', () {
      final now = DateTime.utc(2026, 12, 2).toIso8601String();
      expect(
        RecordedEvent.fromStored({
          'kind': 'log',
          'at': now,
          'fields': {'level': 'fatal', 'message': 'x'},
        }),
        isNull,
      );
      expect(
        RecordedEvent.fromStored({
          'kind': 'navigation',
          'at': now,
          'fields': {'action': 'push'},
        }),
        isNull,
      );
      expect(
        RecordedEvent.fromStored({
          'kind': 'http',
          'at': now,
          'fields': {'method': 'GET'},
        }),
        isNull,
      );
      final clipped = RecordedEvent.fromStored({
        'kind': 'log',
        'at': now,
        'fields': {'level': 'info', 'message': 'a' * 5000},
      })!;
      expect((clipped.fields['message']! as String).length, maxLogMessage);
    });

    test(
      'RemoteConfig recovers when cached refreshAfterSeconds is corrupted',
      () async {
        final dir = Directory.systemTemp.createTempSync('nabrila-rc-corrupt');
        addTearDown(() => dir.deleteSync(recursive: true));
        final cache = File('${dir.path}/loop/config.json')
          ..createSync(recursive: true)
          ..writeAsStringSync(
            jsonEncode({
              'appKey': 'nbr_x',
              'blockedDevices': <String>[],
              'refreshAfterSeconds': 'corrupted',
              'fetchedAt': DateTime.utc(2026, 12, 1).toIso8601String(),
            }),
          );
        var fetched = 0;
        final rc = RemoteConfig(
          client: MockClient((_) async {
            fetched++;
            return http.Response(
              jsonEncode({
                'sdk': {'enabled': false},
                'replay': {'blockedDevices': <String>[]},
                'refreshAfterSeconds': 600,
              }),
              200,
            );
          }),
          endpoint: 'https://x.test',
          appKey: 'nbr_x',
          storageDir: () async => dir,
          deviceModel: () async => 'pixel 8',
        );
        await rc.apply(() {});
        expect(fetched, 1);
        expect((await rc.cachedSdk()).enabled, isFalse);
        expect(cache.existsSync(), isTrue);

        // Corrupted huge refreshAfterSeconds (1e20) must clamp to 7 days and not overflow Duration.
        cache.writeAsStringSync(
          jsonEncode({
            'appKey': 'nbr_x',
            'blockedDevices': <String>[],
            'refreshAfterSeconds': 1e20,
            'fetchedAt': DateTime.utc(2026, 12, 1).toIso8601String(),
          }),
        );
        final rcHuge = RemoteConfig(
          client: MockClient((_) async {
            fetched++;
            return http.Response(
              jsonEncode({
                'sdk': {'enabled': true},
                'replay': {'blockedDevices': <String>[]},
                'refreshAfterSeconds': 600,
              }),
              200,
            );
          }),
          endpoint: 'https://x.test',
          appKey: 'nbr_x',
          storageDir: () async => dir,
          deviceModel: () async => 'pixel 8',
          clock: () => DateTime.utc(2026, 12, 10),
        );
        await rcHuge.apply(() {});
        expect(fetched, 2);
        expect((await rcHuge.cachedSdk()).enabled, isTrue);
      },
    );

    test('wakeHeld while a background drain is running triggers another drain pass', () async {
      final dir = Directory.systemTemp.createTempSync('nabrila-wake-running');
      addTearDown(() => dir.deleteSync(recursive: true));
      var now = DateTime.utc(2026, 11, 26, 12);
      var quota = true;
      final otherStarted = Completer<void>();
      final releaseOther = Completer<void>();
      final sent = <String>[];
      var n = 0;

      final delivery = ReportDelivery(
        client: MockClient((req) async {
          n++;
          if (req.headers['Authorization'] == 'Bearer nbr_other') {
            if (!otherStarted.isCompleted) otherStarted.complete();
            await releaseOther.future;
            sent.add('other');
            return http.Response('{"id":"other"}', 201);
          }
          if (quota) {
            return http.Response('{"error":"quota"}', 429);
          }
          sent.add('ok_$n');
          return http.Response('{"id":"ok_$n"}', 201);
        }),
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_main',
        storageDir: () async => dir,
        clock: () => now,
        sleep: (_) async {},
        random: Random(1),
      );
      addTearDown(delivery.dispose);

      // 1. Put a report on plan hold for nbr_main.
      final held = (await delivery.keep(
        SealedReport(envelope: Uint8List(34), key: Uint8List(32)),
      ))!;
      await delivery.deliver(
        SealedReport(envelope: Uint8List(34), key: Uint8List(32)),
        held,
      );
      delivery.release(held);
      await delivery.drain();

      // 2. Add a report for a different app key so drain() stays running on it.
      now = now.add(const Duration(seconds: 1));
      final otherDelivery = ReportDelivery(
        client: MockClient((_) async => http.Response('{}', 503)),
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_other',
        storageDir: () async => dir,
        clock: () => now,
      );
      final other = (await otherDelivery.keep(
        SealedReport(envelope: Uint8List(34), key: Uint8List(32)),
      ))!;
      otherDelivery.dispose();
      expect(other.name, isNotEmpty);

      // 3. Start drain on main delivery: skips held (not due), pauses on nbr_other.
      quota = false;
      final draining = delivery.drain();
      await otherStarted.future;

      // 4. Foreground deliver succeeds while drain is running -> wakes held!
      now = now.add(const Duration(seconds: 1));
      final fresh = (await delivery.keep(
        SealedReport(envelope: Uint8List(34), key: Uint8List(32)),
      ))!;
      final outcome = await delivery.deliver(
        SealedReport(envelope: Uint8List(34), key: Uint8List(32)),
        fresh,
      );
      expect(outcome.result, isNotNull);

      // Do NOT call release(fresh) yet so we prove wakeHeld() itself set _drainAgain = true.
      releaseOther.complete();
      await draining;
      delivery.release(fresh);

      // All 3 uploaded: nbr_other, fresh, and woken held report.
      expect(sent.length, 3);
    });
  });
}
