// The example app, as it is, with the SDK on: no observer and no wrapped
// client, and the report still has its screens and its calls.
// ignore_for_file: implementation_imports
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/manifest.dart';
import 'package:nabrila/src/network_hook.dart';
import 'package:nabrila/src/runtime.dart';
import 'package:nabrila_example/main.dart';

void main() {
  testWidgets('screens and calls reach the report with zero config', (
    tester,
  ) async {
    final runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      // Only the SDK's own config call goes here; the app's calls do not.
      client: MockClient((_) async => http.Response('{}', 200)),
      storageDir: () async => null,
    );
    Nabrila.debugSetRuntime(runtime);
    addTearDown(() => Nabrila.debugSetRuntime(null));
    // What `Nabrila.run` does before the app starts. The test binding's
    // own `HttpOverrides` (every call answers 400) stays in the chain.
    NabrilaHttpOverrides.install();
    addTearDown(NabrilaHttpOverrides.debugUninstall);

    await tester.pumpWidget(const NabrilaScope(child: ExampleApp()));
    // The scope starts the screen finder after the first frame.
    await tester.runAsync(() async {
      for (var i = 0; i < 40 && runtime.activeRoute == null; i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });

    await tester.tap(find.text('Open details'));
    await tester.pumpAndSettle();
    expect(runtime.activeRoute, '/details');
    // The system back button.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Call with http'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Call with Dio'));
    await tester.pumpAndSettle();

    final manifest = buildManifest(
      capturedAt: DateTime.now(),
      note: '',
      app: const AppInfo(appName: 'example', appVersion: '1', buildNumber: '1'),
      activeRoute: runtime.activeRoute,
      device: const DeviceInfo(
        platform: 'test',
        osVersion: 'test',
        logicalWidth: 400,
        logicalHeight: 800,
        pixelRatio: 2,
        textScaleFactor: 1,
        locale: 'es',
      ),
      events: runtime.buffer,
    );
    final events = manifest['events']! as List<Map<String, Object?>>;
    final screens = [
      for (final e in events)
        if (e['kind'] == 'navigation') '${e['action']} ${e['toRoute']}',
    ];
    final calls = [
      for (final e in events)
        if (e['kind'] == 'http') '${e['method']} ${e['sanitizedUrl']}',
    ];
    expect(screens, ['push /', 'push /details', 'pop /']);
    expect(calls, [
      'GET https://example.com/?token=[REDACTED]',
      'GET https://example.com/missing',
    ]);
    expect((manifest['app']! as Map)['activeRoute'], '/');
    runtime.delivery.dispose();
  });
}
