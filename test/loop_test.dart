import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nabrila/src/loop_store.dart';
import 'package:nabrila/src/manifest.dart';
import 'package:nabrila/src/remote_config.dart';

Future<Directory?> Function() _tempDir() {
  final dir = Directory.systemTemp.createTempSync('nabrila-loop-test');
  addTearDown(() => dir.deleteSync(recursive: true));
  return () async => dir;
}

void main() {
  test('commit cases match the shared vectors', () {
    final all =
        jsonDecode(File('test/vectors/status.json').readAsStringSync()) as Map;
    final cases = ((all['commitCases'] as Map)['cases'] as List).cast<Map>();
    for (final c in cases) {
      expect(commitOf(c['input'] as String), c['expected'], reason: '$c');
    }
  });

  group('sent reports list', () {
    var now = DateTime.utc(2026, 12, 1, 12);
    late LoopStore store;
    late Future<Directory?> Function() storage;

    setUp(() {
      now = DateTime.utc(2026, 12, 1, 12);
      storage = _tempDir();
      store = LoopStore(storageDir: storage, clock: () => now);
    });

    Future<void> remember(String id, {String? expiresAt}) => store.remember(
      id: id,
      key: [1, 2, 3],
      endpoint: 'https://x.test',
      appKey: 'nbr_x',
      expiresAt: expiresAt,
    );

    Future<Map<String, Object?>> saved() async =>
        (jsonDecode(await (await store.file())!.readAsString()) as Map)
            .cast<String, Object?>();

    test('keeps the id and the key, and no secret of any other kind', () async {
      await remember('r1');
      final entry = ((await saved())['reports'] as Map)['r1'] as Map;
      expect(entry['key'], base64Encode([1, 2, 3]));
      expect(entry.keys, containsAll(['endpoint', 'appKey', 'sentAt']));
      expect(entry.containsKey('verdictSecret'), isFalse);
    });

    test('keeps the newest 50', () async {
      for (var i = 0; i < 55; i++) {
        now = now.add(const Duration(minutes: 1));
        await remember('r$i');
      }
      final reports = (await saved())['reports'] as Map;
      expect(reports, hasLength(LoopStore.maxReports));
      expect(reports.containsKey('r54'), isTrue);
      expect(reports.containsKey('r4'), isFalse);
    });

    test('drops what is older than 31 days or expired', () async {
      await remember('old');
      now = now.add(const Duration(days: 32));
      await remember('fresh');
      await remember('gone', expiresAt: '2026-01-01T00:00:00Z');
      final reports = (await saved())['reports'] as Map;
      expect(reports.keys, ['fresh']);
    });

    test('delete wipes the file', () async {
      await remember('r1');
      await store.delete();
      expect(await (await store.file())!.exists(), isFalse);
    });
  });

  group('remote replay switch', () {
    test('globs match "manufacturer model"', () {
      expect(matchesDevice('samsung sm-a15*', 'samsung sm-a155f'), isTrue);
      expect(matchesDevice('samsung sm-a15*', 'samsung sm-a255f'), isFalse);
      expect(matchesDevice('*exynos*', 'samsung exynos 850'), isTrue);
      expect(matchesDevice('xiaomi (redmi)', 'xiaomi (redmi)'), isTrue);
      expect(matchesDevice('xiaomi', 'xiaomi 13'), isFalse);
    });

    test('a blocked model turns replay off, kept for offline starts', () async {
      final storage = _tempDir();
      var fetches = 0;
      RemoteConfig config({bool online = true}) => RemoteConfig(
        client: MockClient((request) async {
          fetches++;
          if (!online) throw const SocketException('down');
          expect(request.url.path, '/api/v1/config');
          return http.Response(
            jsonEncode({
              'replay': {
                'blockedDevices': ['samsung sm-a15*'],
              },
              'refreshAfterSeconds': 86400,
            }),
            200,
          );
        }),
        endpoint: 'https://x.test',
        appKey: 'nbr_x',
        storageDir: storage,
        deviceModel: () async => 'Samsung SM-A155F',
      );
      var off = 0;
      await config().apply(() => off++);
      expect(off, 1);
      // Next start, offline: the kept answer still turns it off.
      await config(online: false).apply(() => off++);
      expect(off, 2);
      expect(fetches, 1);
    });

    test(
      'a blocked model is asked again when due and can be unblocked',
      () async {
        final storage = _tempDir();
        var now = DateTime.utc(2026, 11, 28);
        var blocked = true;
        var fetches = 0;
        RemoteConfig config() => RemoteConfig(
          client: MockClient((_) async {
            fetches++;
            return http.Response(
              jsonEncode({
                'replay': {
                  'blockedDevices': blocked ? ['samsung sm-a15*'] : <String>[],
                },
                'refreshAfterSeconds': 3600,
              }),
              200,
            );
          }),
          endpoint: 'https://x.test',
          appKey: 'nbr_x',
          storageDir: storage,
          deviceModel: () async => 'Samsung SM-A155F',
          clock: () => now,
        );
        var off = 0;
        var on = 0;
        await config().apply(() => off++, enableReplay: () => on++);
        expect((off, on, fetches), (1, 0, 1));
        // Not due yet: the kept block applies without asking.
        await config().apply(() => off++, enableReplay: () => on++);
        expect((off, on, fetches), (2, 0, 1));
        // Due, and the model is no longer blocked: replay comes back.
        blocked = false;
        now = now.add(const Duration(hours: 2));
        await config().apply(() => off++, enableReplay: () => on++);
        expect((off, on, fetches), (3, 1, 2));
      },
    );

    test('a model not on the list keeps replay on', () async {
      var off = 0;
      await RemoteConfig(
        client: MockClient(
          (_) async => http.Response(
            '{"replay":{"blockedDevices":["samsung sm-a15*"]}}',
            200,
          ),
        ),
        endpoint: 'https://x.test',
        appKey: 'nbr_x',
        storageDir: _tempDir(),
        deviceModel: () async => 'google pixel 8',
      ).apply(() => off++);
      expect(off, 0);
    });
  });
}
