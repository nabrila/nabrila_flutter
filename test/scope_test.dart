import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/native_api.g.dart';
import 'package:nabrila/src/runtime.dart';

import 'support/open_envelope.dart';

Widget _app() => NabrilaScope(
  child: MaterialApp(
    navigatorObservers: [Nabrila.navigatorObserver],
    initialRoute: '/home',
    routes: {
      '/home': (context) => Scaffold(
        body: Column(
          children: [
            ElevatedButton(
              onPressed: () => Navigator.of(context).pushNamed('/next?x=1'),
              child: const Text('Pay now'),
            ),
            NabrilaMask(
              child: ElevatedButton(
                onPressed: () {},
                child: const Text('Card 4242'),
              ),
            ),
            TextField(controller: TextEditingController(text: 'hunter2')),
          ],
        ),
      ),
      '/next?x=1': (context) => const Scaffold(body: Text('Next')),
    },
  ),
);

final _bug = find.byIcon(Icons.bug_report_outlined);

/// A fresh outbox folder per test, so no report leaks between tests.
Future<Directory?> Function() _freshOutbox() {
  final dir = Directory.systemTemp.createTempSync('nabrila-scope-test');
  addTearDown(() => dir.deleteSync(recursive: true));
  return () async => dir;
}

/// Pumps real time until [done] or [timeout] passes. Time, not a count of
/// pumps: on a slow runner each pump takes longer, and a send that seals on
/// another isolate or waits out its quick retries (about 5 s in all) must
/// not be cut short.
Future<void> _until(
  WidgetTester tester,
  bool Function() done, {
  Duration timeout = const Duration(seconds: 30),
}) async {
  await tester.runAsync(() async {
    final clock = Stopwatch()..start();
    while (clock.elapsed < timeout && !done()) {
      await tester.pump();
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
    await tester.pump();
  });
  await tester.pump();
}

/// Opens the flow and goes to its second step, where Send is.
Future<void> _openToSend(WidgetTester tester) async {
  await tester.runAsync(() async => tester.tap(_bug));
  await _until(tester, () => find.text('Next').evaluate().isNotEmpty);
  await tester.tap(find.text('Next'));
  await tester.pump();
}

void main() {
  tearDown(() => Nabrila.debugSetRuntime(null));

  testWidgets('disabled: no button and nothing recorded', (tester) async {
    await tester.pumpWidget(_app());
    expect(_bug, findsNothing);
    await tester.tap(find.text('Pay now'));
    await tester.pumpAndSettle();
    expect(find.text('Next'), findsOneWidget);
    expect(Nabrila.isEnabled, isFalse);
  });

  testWidgets('enabled: taps and routes land in the buffer', (tester) async {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(_app());
    expect(_bug, findsOneWidget);

    await tester.tap(find.text('Pay now'));
    await tester.pumpAndSettle();
    final events = runtime.buffer.toJson();
    final tap = events.firstWhere((e) => e['kind'] == 'tap');
    expect(tap['targetHint'], 'Pay now');
    expect(tap['xNorm'], inInclusiveRange(0, 1));
    final nav = events.where((e) => e['kind'] == 'navigation').toList();
    expect(
      nav.any((e) => e['toRoute'] == '/next' && e['action'] == 'push'),
      isTrue,
    );
    expect(runtime.activeRoute, '/next');
  });

  testWidgets('a tap in a mask or a text field never reveals content', (
    tester,
  ) async {
    final runtime = NabrilaRuntime(appKey: 'nbr_test');
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(_app());

    await tester.tap(find.text('Card 4242'));
    await tester.tap(find.byType(TextField));
    final taps = runtime.buffer
        .toJson()
        .where((e) => e['kind'] == 'tap')
        .toList();
    expect(taps[0]['targetHint'], isNull);
    // Where a finger lands on a masked PIN pad spells the PIN (CL-05).
    expect(taps[0]['xNorm'], isNull);
    expect(taps[0]['yNorm'], isNull);
    expect(taps[1]['targetHint'], 'TextField');
    expect(taps[1]['xNorm'], isA<double>());
    final all = runtime.buffer.toJson().toString();
    expect(all.contains('4242'), isFalse);
    expect(all.contains('hunter2'), isFalse);
  });

  testWidgets('capture flow: draw, write a note, send and get the link', (
    tester,
  ) async {
    final requests = <http.Request>[];
    final runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      client: MockClient((request) async {
        // The config the SDK asks for after the first frame is not a report.
        if (request.url.path == '/api/v1/config') {
          return http.Response('{}', 200);
        }
        requests.add(request);
        return http.Response(
          '{"id":"rep1","expiresAt":"x","keyCustody":"none"}',
          201,
        );
      }),
      storageDir: _freshOutbox(),
    );
    Nabrila.debugSetRuntime(runtime);
    final phone = tester.binding.defaultBinaryMessenger;
    const version = BasicMessageChannel<Object?>(
      'dev.flutter.pigeon.nabrila.NabrilaNativeApi.systemVersion',
      NabrilaNativeApi.pigeonChannelCodec,
    );
    phone.setMockDecodedMessageHandler<Object?>(
      version,
      (_) async => <Object?>['Android 16 (API 36)'],
    );
    addTearDown(() => phone.setMockDecodedMessageHandler(version, null));
    Nabrila.setContext('env', 'staging');
    Nabrila.setContext('auth_token', 'abc');
    await tester.pumpWidget(_app());
    final payCenter = tester.getCenter(find.text('Pay now'));
    final screen = tester.getSize(find.byType(MaterialApp).first);

    await tester.runAsync(() async {
      await tester.tap(_bug);
      for (var i = 0; i < 20 && find.text('Next').evaluate().isEmpty; i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    });
    await tester.pump();
    // Step 1 is the screenshot alone: no field of its own, no Send.
    expect(find.byType(TextField), findsOneWidget, reason: "the app's own");
    expect(find.text('Send'), findsNothing);

    // The tester points at the button.
    await tester.tap(find.byTooltip('Point'));
    await tester.pump();
    final picture = tester.getRect(find.byType(RawImage));
    await tester.tapAt(
      picture.topLeft +
          Offset(
            payCenter.dx / screen.width * picture.width,
            payCenter.dy / screen.height * picture.height,
          ),
    );
    await tester.pump();
    expect(find.textContaining('"Pay now"'), findsOneWidget);
    expect(find.textContaining('test/scope_test.dart:'), findsOneWidget);

    // Step 2: the kind, the note and what is sent, in plain words.
    await tester.tap(find.text('Next'));
    await tester.pump();
    await tester.tap(find.text('Looks wrong'));
    await tester.pump();
    expect(find.textContaining('"Pay now"'), findsOneWidget);
    expect(find.text('This screenshot, with your marks'), findsOneWidget);
    expect(find.text('Encrypted on this phone before it leaves'), findsOne);

    // The whole list, before sending.
    await tester.tap(find.text('What gets sent'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Data from the app: env, auth_token'), findsOne);
    expect(find.textContaining('native views'), findsOneWidget);
    await tester.tapAt(const Offset(5, 5));
    await tester.pumpAndSettle();

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );
    await tester.enterText(find.byType(TextField).last, 'The pay button hangs');
    await tester.runAsync(() async {
      await tester.tap(find.text('Send'));
      // Waits for the screen, not for the request: the answer is read, stored in the outbox and
      // shown a few turns after the request leaves, and a slow CI runner needs those turns.
      for (
        var i = 0;
        i < 100 && find.text('Report ready').evaluate().isEmpty;
        i++
      ) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
      await tester.pump();
    });
    await tester.pump();
    expect(requests.length, 1);
    expect(requests.single.headers['Authorization'], 'Bearer nbr_test');
    expect(requests.single.bodyBytes.sublist(0, 4), [0x4e, 0x42, 0x52, 0x31]);
    expect(find.text('Report ready'), findsOneWidget);
    // The full link is copied as the screen opens, and never shown (CL-26).
    await _until(tester, () => copied != null);
    await _until(
      tester,
      () => find.text('The link is on your clipboard.').evaluate().isNotEmpty,
    );
    final link = copied!;
    expect(link, contains('https://nabrila.com/r/rep1#k='));
    expect(find.textContaining('#k='), findsNothing);
    final key = base64Url.decode(base64Url.normalize(link.split('#k=').last));
    final opened = await tester.runAsync(
      () => openEnvelope(requests.single.bodyBytes, key),
    );
    final manifest = opened!.manifest;
    expect(manifest['kind'], 'visual');
    expect((manifest['device']! as Map)['osVersion'], 'Android 16 (API 36)');
    expect(manifest['context'], {'env': 'staging', 'auth_token': '[REDACTED]'});
    final element = manifest['element']! as Map;
    expect(element['label'], 'Pay now');
    expect(element['widget'], 'ElevatedButton');
    expect((element['source']! as Map)['file'], 'test/scope_test.dart');
    expect(element['xNorm'], closeTo(payCenter.dx / screen.width, 0.02));
  });

  for (final locale in const [Locale('es'), Locale('pt'), Locale('en')]) {
    testWidgets('a 320 pt phone in $locale: nothing overflows', (tester) async {
      tester.view
        ..physicalSize = const Size(320, 568)
        ..devicePixelRatio = 1;
      tester.platformDispatcher.localeTestValue = locale;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearLocaleTestValue);
      final runtime = NabrilaRuntime(
        appKey: 'nbr_test',
        storageDir: _freshOutbox(),
      );
      Nabrila.debugSetRuntime(runtime);
      Nabrila.setContext('env', 'staging');
      await tester.pumpWidget(_app());
      await tester.runAsync(() async {
        await tester.tap(_bug);
        for (
          var i = 0;
          i < 20 && find.byType(RawImage).evaluate().isEmpty;
          i++
        ) {
          await tester.pump();
          await Future<void>.delayed(const Duration(milliseconds: 50));
        }
      });
      await tester.pump();
      expect(find.byType(RawImage), findsOneWidget);
      // A point marked, every kind picked and the sheet opened: the longest
      // texts of the flow, all on screen, in both steps.
      await tester.tap(find.byIcon(Icons.my_location));
      await tester.pump();
      await tester.tapAt(tester.getCenter(find.byType(RawImage)));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.tap(find.byType(FilledButton));
      await tester.pump();
      await tester.tap(find.byType(ChoiceChip).at(2));
      await tester.pump();
      expect(tester.takeException(), isNull);
      await tester.ensureVisible(find.byIcon(Icons.lock_outline));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.lock_outline));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      runtime.delivery.dispose();
    });
  }

  testWidgets('no network: the report waits on the phone and goes out later', (
    tester,
  ) async {
    var down = true;
    var posts = 0;
    var now = DateTime.utc(2026, 11, 26, 12);
    final runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      clock: () => now,
      client: MockClient((request) async {
        // The config the SDK asks for after the first frame is not a report.
        if (request.url.path == '/api/v1/config') {
          return http.Response('{}', 200);
        }
        posts++;
        if (down) throw const SocketException('Network is unreachable');
        return http.Response(
          '{"id":"rep9","expiresAt":"x","keyCustody":"none"}',
          201,
        );
      }),
      storageDir: _freshOutbox(),
    );
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(_app());

    await _openToSend(tester);
    await tester.runAsync(() async => tester.tap(find.text('Send')));
    // Three quick attempts, one and three seconds apart.
    await _until(
      tester,
      () => find.textContaining('saved on this phone').evaluate().isNotEmpty,
    );
    expect(posts, 3);
    expect(find.textContaining('No connection'), findsOneWidget);
    expect(find.textContaining('saved on this phone'), findsOneWidget);

    // The network comes back; the next attempt is due 30 s (±20 %) after
    // the failed send, and the tester closes the flow after that.
    down = false;
    now = now.add(const Duration(minutes: 1));
    await tester.runAsync(() async => tester.tap(find.text('Close')));
    await _until(
      tester,
      () => find.text('A saved report was sent.').evaluate().isNotEmpty,
    );
    expect(find.text('A saved report was sent.'), findsOneWidget);
    expect(
      runtime.delivery.delivered.value.single.link,
      contains('/r/rep9#k='),
    );
    await tester.tap(find.bySemanticsLabel('Close'));
    await tester.pump();
    expect(find.text('A saved report was sent.'), findsNothing);
    // The screen finder times its rescans with a real stopwatch; on a busy
    // machine a second may pass between frames and it queues one more scan.
    await tester.pump(Duration.zero);
    runtime.delivery.dispose();
  });

  testWidgets('a double tap on Send makes one report', (tester) async {
    var posts = 0;
    final runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      client: MockClient((request) async {
        // The config the SDK asks for after the first frame is not a report.
        if (request.url.path == '/api/v1/config') {
          return http.Response('{}', 200);
        }
        posts++;
        return http.Response(
          '{"id":"rep1","expiresAt":"x","keyCustody":"none"}',
          201,
        );
      }),
      storageDir: _freshOutbox(),
    );
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(_app());
    await _openToSend(tester);
    final send = find.text('Send');
    await tester.runAsync(() async {
      await tester.tap(send);
      await tester.tap(send, warnIfMissed: false);
    });
    await _until(tester, () => find.text('Report ready').evaluate().isNotEmpty);
    expect(find.text('Report ready'), findsOneWidget);
    expect(posts, 1);
    runtime.delivery.dispose();
  });

  testWidgets('too large: back to editing, and the next send is new', (
    tester,
  ) async {
    var posts = 0;
    final runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      client: MockClient((request) async {
        // The config the SDK asks for after the first frame is not a report.
        if (request.url.path == '/api/v1/config') {
          return http.Response('{}', 200);
        }
        posts++;
        return http.Response('{"error":"too_large"}', 413);
      }),
      storageDir: _freshOutbox(),
    );
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(_app());
    await _openToSend(tester);
    await tester.runAsync(() async => tester.tap(find.text('Send')));
    await _until(
      tester,
      () => find.text('Back to editing').evaluate().isNotEmpty,
    );
    expect(find.text('Try again'), findsNothing);
    await tester.tap(find.text('Back to editing'));
    await tester.pump();
    expect(find.text('Send'), findsOneWidget);
    expect(posts, 1);
    runtime.delivery.dispose();
  });
}
