import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/loop_store.dart';
import 'package:nabrila/src/my_reports.dart';
import 'package:nabrila/src/runtime.dart';

// The link of a report is the only way in: nobody loses it by closing the last
// screen, and the phone that sent it can find it again.

final _bug = find.byIcon(Icons.bug_report_outlined);

Future<void> _until(WidgetTester tester, Finder finder) async {
  await tester.runAsync(() async {
    final clock = Stopwatch()..start();
    while (clock.elapsed < const Duration(seconds: 20) &&
        finder.evaluate().isEmpty) {
      await tester.pump(const Duration(milliseconds: 50));
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }
  });
  await tester.pump();
  expect(finder, findsOneWidget);
}

Future<List<String>> _start(
  WidgetTester tester, {
  required bool refuseCopy,
  bool keeps = true,
}) async {
  final copies = <String>[];
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
    SystemChannels.platform,
    (call) async {
      if (call.method == 'Clipboard.setData') {
        if (refuseCopy) throw PlatformException(code: 'denied');
        copies.add((call.arguments as Map)['text'] as String);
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
  final dir = Directory.systemTemp.createTempSync('nabrila-mine-test');
  addTearDown(() => dir.deleteSync(recursive: true));
  // A file where the folder should be: the list cannot be written.
  if (!keeps) File('${dir.path}/loop').writeAsStringSync('');
  final runtime = NabrilaRuntime(
    appKey: 'nbr_test',
    storageDir: () async => dir,
    client: MockClient(
      (request) async => request.method == 'POST'
          ? http.Response(
              jsonEncode({
                'id': 'rep1',
                'keyCustody': 'device',
                'expiresAt': null,
              }),
              201,
            )
          : http.Response('', 404),
    ),
  );
  addTearDown(runtime.delivery.dispose);
  addTearDown(() => Nabrila.debugSetRuntime(null));
  Nabrila.debugSetRuntime(runtime);
  await tester.pumpWidget(
    const NabrilaScope(
      child: MaterialApp(home: Scaffold(body: Text('Home'))),
    ),
  );
  return copies;
}

Future<void> _toDescribe(WidgetTester tester) async {
  await tester.runAsync(() async => tester.tap(_bug));
  await _until(tester, find.text('Next'));
  await tester.tap(find.text('Next'));
  await tester.pump();
}

Future<void> _send(WidgetTester tester) async {
  await _toDescribe(tester);
  await tester.runAsync(() async => tester.tap(find.text('Send')));
  await _until(tester, find.text('Report ready'));
  await tester.pump(const Duration(seconds: 2));
}

void main() {
  testWidgets('a link nobody took is asked about, and found again later', (
    tester,
  ) async {
    await _start(tester, refuseCopy: true);
    await _send(tester);
    await tester.runAsync(() async => tester.tap(find.text('Close')));
    await _until(tester, find.text('Close without the link?'));
    expect(find.textContaining('It stays in My reports'), findsOneWidget);
    // Back answers the question and stays.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.text('Report ready'), findsOneWidget);
    // And asks it, as the button does.
    await tester.runAsync(tester.binding.handlePopRoute);
    await _until(tester, find.text('Close without the link?'));
    await tester.runAsync(() async {
      await tester.tap(find.text('Close').last);
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(find.text('Report ready'), findsNothing);

    await _toDescribe(tester);
    final mine = find.text('My reports (1)');
    await _until(tester, mine);
    await tester.ensureVisible(mine);
    await tester.tap(mine);
    await tester.pumpAndSettle();
    expect(find.textContaining('#k='), findsNothing);
    final copies = <String>[];
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copies.add((call.arguments as Map)['text'] as String);
        }
        return null;
      },
    );
    await tester.runAsync(() async => tester.tap(find.byTooltip('Copy link')));
    await _until(tester, find.byTooltip('Link copied'));
    expect(copies.single, startsWith('https://nabrila.com/r/rep1#k='));
    // Back closes the list, not the report being written.
    await tester.binding.handlePopRoute();
    await tester.pumpAndSettle();
    expect(find.byTooltip('Link copied'), findsNothing);
    expect(find.text('Send'), findsOneWidget);
  });

  testWidgets('a phone that could not keep it says so', (tester) async {
    await _start(tester, refuseCopy: true, keeps: false);
    await _send(tester);
    await tester.runAsync(() async => tester.tap(find.text('Close')));
    await _until(tester, find.text('Close without the link?'));
    expect(find.textContaining('not be able to get it back'), findsOneWidget);
  });

  testWidgets('a copied link closes with no question', (tester) async {
    final copies = await _start(tester, refuseCopy: false);
    await _send(tester);
    expect(copies, hasLength(1));
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.text('Report ready'), findsNothing);
    expect(find.text('Close without the link?'), findsNothing);
  });

  test('the list is newest first and skips what is damaged', () async {
    final dir = Directory.systemTemp.createTempSync('nabrila-mine-test');
    addTearDown(() => dir.deleteSync(recursive: true));
    var now = DateTime.utc(2026, 12, 24, 10);
    final store = LoopStore(storageDir: () async => dir, clock: () => now);
    Future<void> remember(String id, String endpoint) => store.remember(
      id: id,
      key: Uint8List(32),
      endpoint: endpoint,
      appKey: 'nbr_test',
    );
    await remember('first', 'https://nabrila.com');
    now = now.add(const Duration(hours: 1));
    await remember('second', 'https://staging.test/');
    final file = File('${dir.path}/loop/sent.json');
    final state = jsonDecode(file.readAsStringSync()) as Map;
    (state['reports'] as Map)['bad'] = {
      'key': '%%',
      'sentAt': now.toIso8601String(),
    };
    file.writeAsStringSync(jsonEncode(state));

    final list = await store.list();
    final key = 'A' * 43;
    expect(list.map((report) => report.link), [
      'https://staging.test/r/second#k=$key',
      'https://nabrila.com/r/first#k=$key',
    ]);
    expect(whenSent(DateTime(2026, 1, 5, 9, 3)), '2026-01-05 09:03');
  });
}
