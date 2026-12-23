import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/events.dart';
import 'package:nabrila/src/manifest.dart';

void main() {
  final t0 = DateTime.utc(2026, 11, 26, 12);

  test('the ring buffer keeps only the last 150 events', () {
    final buffer = EventBuffer();
    for (var i = 0; i < 200; i++) {
      buffer.add(
        RecordedEvent.log(
          at: t0.add(Duration(milliseconds: i)),
          level: 'info',
          message: 'm$i',
        ),
      );
    }
    final json = buffer.toJson();
    expect(json.length, 150);
    expect(json.first['message'], 'm50');
    expect(json.last['message'], 'm199');
    expect(json.first['tMs'], 0);
    expect(json.last['tMs'], 149);
  });

  test('events carry the shape of architecture 3.4', () {
    final buffer = EventBuffer()
      ..add(
        RecordedEvent.navigation(
          at: t0,
          action: 'push',
          fromRoute: '/cart',
          toRoute: '/checkout',
        ),
      )
      ..add(
        RecordedEvent.tap(
          at: t0.add(const Duration(seconds: 1)),
          xNorm: 1.4,
          yNorm: -2,
          targetHint: 'x' * 200,
        ),
      )
      ..add(
        RecordedEvent.http(
          at: t0.add(const Duration(seconds: 2)),
          method: 'POST',
          sanitizedUrl: 'https://a.example/x',
          statusCode: 502,
          durationMs: 10,
        ),
      );
    final json = buffer.toJson();
    expect(json[0], {
      'kind': 'navigation',
      'tMs': 0,
      'action': 'push',
      'fromRoute': '/cart',
      'toRoute': '/checkout',
    });
    expect(json[1]['kind'], 'tap');
    expect(json[1]['xNorm'], 1.0);
    expect(json[1]['yNorm'], 0.0);
    expect((json[1]['targetHint'] as String).length, 80);
    expect(json[2]['statusCode'], 502);
    expect(json[2].containsKey('reqHeaders'), isFalse);
  });

  test('a swipe has a way, and one read back from disk keeps it', () {
    final at = DateTime(2026);
    RecordedEvent tap(double? x) =>
        RecordedEvent.tap(at: at, xNorm: x, yNorm: x, targetHint: null)
          ..swiped(SwipeWay.of(-30, 12));
    expect(tap(.5).fields['swipe'], 'left');
    expect(tap(null).fields.containsKey('swipe'), isFalse);
    expect([SwipeWay.of(1, 9), SwipeWay.of(9, 1)].map((way) => way.name), [
      'down',
      'right',
    ]);
    RecordedEvent? stored(Object? swipe) => RecordedEvent.fromStored({
      'kind': 'tap',
      'at': at.toIso8601String(),
      'fields': {'xNorm': .5, 'yNorm': .5, 'swipe': swipe},
    });
    expect(stored('up')!.fields['swipe'], 'up');
    expect(stored('nowhere')!.fields.containsKey('swipe'), isFalse);
  });

  test('the manifest carries the build commit only when it is one', () {
    Map<String, Object?> appOf(String commit) =>
        buildManifest(
              capturedAt: t0,
              note: '',
              app: AppInfo(
                appName: 'Demo',
                appVersion: '1.0',
                buildNumber: '7',
                commit: commit,
              ),
              activeRoute: null,
              device: const DeviceInfo(
                platform: 'android',
                osVersion: '15',
                logicalWidth: 412,
                logicalHeight: 915,
                pixelRatio: 2.6,
                textScaleFactor: 1,
                locale: null,
              ),
              events: EventBuffer(),
            )['app']
            as Map<String, Object?>;
    expect(appOf(' 3F2A9C1 ')['commit'], '3f2a9c1');
    expect(appOf('a' * 40)['commit'], 'a' * 40);
    expect(appOf('').containsKey('commit'), isFalse);
    expect(appOf('main').containsKey('commit'), isFalse);
    expect(appOf('abc12').containsKey('commit'), isFalse);
    expect(appOf('a' * 41).containsKey('commit'), isFalse);
  });

  test('the manifest has the required fields and caps the note', () {
    final manifest = buildManifest(
      capturedAt: t0,
      note: '  ${'n' * 1200}  ',
      app: const AppInfo(appName: 'Demo', appVersion: '1.0', buildNumber: '7'),
      activeRoute: '/home',
      device: const DeviceInfo(
        platform: 'android',
        osVersion: '15',
        logicalWidth: 412,
        logicalHeight: 915,
        pixelRatio: 2.6,
        textScaleFactor: 1,
        locale: 'es-BO',
      ),
      events: EventBuffer(),
    );
    expect(manifest['schemaVersion'], 1);
    expect(manifest['capturedAt'], '2026-11-26T12:00:00.000Z');
    expect((manifest['note'] as String).length, 1000);
    expect((manifest['app'] as Map)['sdkVersion'], sdkVersion);
    // `flutter test` stamps the version too, as every `flutter` build does.
    expect((manifest['app'] as Map)['flutterVersion'], matches(r'^\d+\.\d+'));
    expect((manifest['app'] as Map)['activeRoute'], '/home');
    expect(manifest['events'], isEmpty);
  });
}
