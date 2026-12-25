import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/guard.dart';
import 'package:nabrila/src/remote_config.dart';
import 'package:nabrila/src/report_types.dart';
import 'package:nabrila/src/runtime.dart';

// T-51 (client): `sdk: { enabled, network }` of GET /api/v1/config is kept
// on disk and applies from the next start, even offline.

final _bug = find.byIcon(Icons.bug_report_outlined);

String _body({bool? enabled, bool? network, bool withSdk = true}) =>
    jsonEncode({
      'replay': {'blockedDevices': <String>[]},
      'refreshAfterSeconds': 300,
      if (withSdk) 'sdk': {'enabled': ?enabled, 'network': ?network},
    });

void main() {
  late Directory dir;
  setUp(() {
    SdkGuard.restart();
    dir = Directory.systemTemp.createTempSync('nabrila-remote-test');
  });
  tearDown(() {
    Nabrila.debugSetRuntime(null);
    SdkGuard.restart();
    dir.deleteSync(recursive: true);
  });

  RemoteConfig config(
    Future<http.Response> Function(http.Request) answer, {
    String appKey = 'nbr_x',
  }) => RemoteConfig(
    client: MockClient(answer),
    endpoint: 'https://x.test',
    appKey: appKey,
    storageDir: () async => dir,
    deviceModel: () async => 'samsung sm-a155f',
  );

  File cache() => File('${dir.path}/loop/config.json');

  group('the config', () {
    test('an absent sdk field means on', () async {
      final c = config((_) async => http.Response(_body(withSdk: false), 200));
      expect((await c.cachedSdk()).enabled, isTrue);
      await c.apply(() {});
      final sdk = await c.cachedSdk();
      expect(sdk.enabled, isTrue);
      expect(sdk.network, isTrue);
    });

    test('the answer is kept and applies offline at the next start', () async {
      final online = config(
        (_) async => http.Response(_body(enabled: false, network: false), 200),
      );
      expect(
        (await online.cachedSdk()).enabled,
        isTrue,
        reason: 'no cache yet',
      );
      await online.apply(() {});
      expect(cache().existsSync(), isTrue);

      var fetches = 0;
      final offline = config((_) async {
        fetches++;
        throw const SocketException('down');
      });
      final sdk = await offline.cachedSdk();
      expect(sdk.enabled, isFalse);
      expect(sdk.network, isFalse);
      expect(fetches, 0, reason: 'cachedSdk only reads the disk');
    });

    test('only an explicit false turns something off', () async {
      final c = config(
        (_) async => http.Response(
          jsonEncode({
            'sdk': {'enabled': 'no', 'network': null},
          }),
          200,
        ),
      );
      await c.apply(() {});
      final sdk = await c.cachedSdk();
      expect(sdk.enabled, isTrue);
      expect(sdk.network, isTrue);
    });

    test('the answer of another app key is not applied', () async {
      await config(
        (_) async => http.Response(_body(enabled: false), 200),
        appKey: 'nbr_other',
      ).apply(() {});
      expect((await config((_) async => throw 0).cachedSdk()).enabled, isTrue);
    });

    test('the SDK switches are kept even when the model is unknown', () async {
      final c = RemoteConfig(
        client: MockClient(
          (_) async => http.Response(_body(enabled: false), 200),
        ),
        endpoint: 'https://x.test',
        appKey: 'nbr_x',
        storageDir: () async => dir,
        deviceModel: () async => null,
      );
      await c.apply(() {});
      expect((await c.cachedSdk()).enabled, isFalse);
    });

    test('a broken cache counts as on', () async {
      cache()
        ..createSync(recursive: true)
        ..writeAsStringSync('{not json');
      expect((await config((_) async => throw 0).cachedSdk()).enabled, isTrue);
    });
  });

  group('at the start of the app', () {
    Future<void> until(WidgetTester tester, bool Function() done) async {
      await tester.runAsync(() async {
        for (var i = 0; i < 60 && !done(); i++) {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await tester.pump();
    }

    void kept({bool? enabled, bool? network}) {
      cache()
        ..createSync(recursive: true)
        ..writeAsStringSync(
          jsonEncode({
            'appKey': 'nbr_test',
            'blockedDevices': <String>[],
            // Stale: asked again at this start.
            'refreshAfterSeconds': 0,
            'fetchedAt': DateTime.utc(2020).toIso8601String(),
            'sdkEnabled': ?enabled,
            'sdkNetwork': ?network,
          }),
        );
    }

    Widget app() => const NabrilaScope(
      child: MaterialApp(home: Scaffold(body: Text('The app'))),
    );

    testWidgets('enabled false: no button, no uploads, saved reports stay, '
        'and the config is still fetched so it can come back on', (
      tester,
    ) async {
      kept(enabled: false);
      var uploads = 0;
      final asked = <String>[];
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: () async => dir,
        client: MockClient((request) async {
          if (request.url.path == '/api/v1/config') {
            asked.add(request.url.path);
            return http.Response(_body(enabled: false), 200);
          }
          uploads++;
          return http.Response('{"id":"r","expiresAt":"x"}', 201);
        }),
      );
      Nabrila.debugSetRuntime(runtime);
      // A report saved by an earlier run, waiting to go out.
      final saved = (await tester.runAsync(
        () => runtime.delivery.keep(
          SealedReport(envelope: Uint8List(64), key: Uint8List(32)),
        ),
      ))!;
      addTearDown(runtime.delivery.dispose);
      final files = dir.listSync().length;

      await tester.pumpWidget(app());
      await until(tester, () => SdkGuard.isOff && asked.isNotEmpty);

      expect(SdkGuard.isOff, isTrue);
      expect(_bug, findsNothing);
      expect(find.text('The app'), findsOneWidget);
      expect(Nabrila.isEnabled, isFalse);
      expect(uploads, 0);
      expect(asked, hasLength(1), reason: 'fetched once, in the background');
      expect(File('${dir.path}/${saved.name}.nbr').existsSync(), isTrue);
      expect(
        dir.listSync().length,
        files,
        reason: 'the reports saved earlier stay on disk',
      );
    });

    testWidgets('a later enabled true turns it back on at the next start', (
      tester,
    ) async {
      kept(enabled: false);
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: () async => dir,
        client: MockClient(
          (request) async => http.Response(_body(enabled: true), 200),
        ),
      );
      Nabrila.debugSetRuntime(runtime);
      await tester.pumpWidget(app());
      await until(tester, () {
        final file = cache();
        return file.existsSync() &&
            (jsonDecode(file.readAsStringSync()) as Map)['sdkEnabled'] == true;
      });
      // This run stays off ...
      expect(SdkGuard.isOff, isTrue);
      expect(_bug, findsNothing);
      // ... and the next one starts on.
      final next = await tester.runAsync(
        () => RemoteConfig(
          client: MockClient((_) async => throw const SocketException('down')),
          endpoint: 'https://x.test',
          appKey: 'nbr_test',
          storageDir: () async => dir,
        ).cachedSdk(),
      );
      expect(next!.enabled, isTrue);
    });

    testWidgets('network false: no HTTP call is recorded', (tester) async {
      kept(network: false);
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: () async => dir,
        client: MockClient(
          (_) async => http.Response(_body(network: false), 200),
        ),
      );
      Nabrila.debugSetRuntime(runtime);
      await tester.pumpWidget(app());
      await until(tester, () => !runtime.captureNetwork);
      expect(runtime.captureNetwork, isFalse);
      expect(SdkGuard.isOff, isFalse);
      expect(_bug, findsOneWidget, reason: 'only the network capture is off');

      final client = NabrilaHttpClient(
        MockClient((_) async => http.Response('ok', 200)),
      );
      await tester.runAsync(() => client.get(Uri.parse('https://api.test/x')));
      expect(
        runtime.buffer.toJson().where((e) => e['kind'] == 'http'),
        isEmpty,
      );
    });

    testWidgets('no cache: everything on, as before', (tester) async {
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: () async => dir,
        client: MockClient((_) async => http.Response(_body(), 200)),
      );
      Nabrila.debugSetRuntime(runtime);
      await tester.pumpWidget(app());
      await until(tester, () => cache().existsSync());
      expect(SdkGuard.isOff, isFalse);
      expect(runtime.captureNetwork, isTrue);
      expect(_bug, findsOneWidget);
    });
  });
}
