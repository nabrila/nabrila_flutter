import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/early_link.dart';
import 'package:nabrila/src/runtime.dart';

import 'support/pump_until.dart';

// The report screens while the report is still being sent (D57).

typedef _Answer = http.Response Function(String id);

http.Response _made(String id, {bool held = false}) => http.Response(
  jsonEncode({'id': id, 'keyCustody': 'none', 'held': held}),
  201,
);

void main() {
  tearDown(() => Nabrila.debugSetRuntime(null));

  late List<String> copies;
  late List<String> ids;
  late Completer<_Answer> answer;
  late NabrilaRuntime runtime;

  bool shows(String text) => find.textContaining(text).evaluate().isNotEmpty;

  /// Opens the flow, sends, and waits for the link that comes before the
  /// answer. The server has the whole report and says nothing until [answer].
  Future<void> sendUntilLink(WidgetTester tester) async {
    final dir = Directory.systemTemp.createTempSync('nabrila-early-flow');
    addTearDown(() => dir.deleteSync(recursive: true));
    File('${dir.path}/loop/config.json')
      ..parent.createSync()
      ..writeAsStringSync(
        jsonEncode({
          'appKey': 'nbr_test',
          'linkAtSend': true,
          'refreshAfterSeconds': 86400,
          'fetchedAt': DateTime.now().toUtc().toIso8601String(),
        }),
      );
    copies = [];
    ids = [];
    answer = Completer();
    final messenger = tester.binding.defaultBinaryMessenger
      ..setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') {
          copies.add((call.arguments as Map)['text'] as String);
        }
        return null;
      });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    runtime = NabrilaRuntime(
      appKey: 'nbr_test',
      storageDir: () async => dir,
      client: MockClient((request) async {
        if (request.method == 'GET') return http.Response('{}', 500);
        ids.add(reportIdOf(request.bodyBytes));
        return (await answer.future)(ids.last);
      }),
    );
    addTearDown(runtime.delivery.dispose);
    Nabrila.debugSetRuntime(runtime);
    await tester.pumpWidget(
      const NabrilaScope(
        child: MaterialApp(home: Scaffold(body: Text('Home'))),
      ),
    );
    await tester.runAsync(
      () async => tester.tap(find.byIcon(Icons.bug_report_outlined)),
    );
    await pumpUntil(tester, () => shows('Next'));
    await tester.tap(find.text('Next'));
    await tester.pump();
    await tester.runAsync(() async => tester.tap(find.text('Send')));
    await pumpUntil(tester, () => copies.isNotEmpty);
    expect(find.text('Sending…'), findsOneWidget);
    expect(shows('still being sent'), isTrue);
    expect(copies.single, contains('/r/${ids.single}#k='));
    expect(copies.single, matches(RegExp(r'&at=\d{10}$')));
  }

  testWidgets('the same screen says when the report is there', (tester) async {
    await sendUntilLink(tester);
    answer.complete(_made);
    await pumpUntil(tester, () => shows('Report ready'));
    expect(shows('still being sent'), isFalse);
    expect(copies, hasLength(1));
    // They have the link: closing asks nothing.
    await tester.tap(find.text('Close'));
    await tester.pump();
    expect(shows('Report ready'), isFalse);
    expect(shows('Close without the link?'), isFalse);
  });

  testWidgets('back closes it, and the report goes once', (tester) async {
    await sendUntilLink(tester);
    await tester.binding.handlePopRoute();
    await tester.pump();
    expect(shows('Sending…'), isFalse);
    expect(shows('Close without the link?'), isFalse);
    await tester.runAsync(() async {
      await runtime.delivery.wake();
      answer.complete(_made);
    });
    var known = 0;
    await pumpUntil(tester, () {
      unawaited(runtime.sent.list().then((sent) => known = sent.length));
      return known > 0;
    });
    expect(ids, hasLength(1));
    expect(runtime.delivery.delivered.value, isEmpty);
    final sent = await tester.runAsync(runtime.sent.list);
    expect(sent!.single.id, ids.single);
  });

  for (final (what, answered, says) in <(String, _Answer, List<String>)>[
    (
      'the network is lost',
      (_) => throw const SocketException('cut'),
      ['No connection', 'the link you already have will open then'],
    ),
    (
      'the month is used up',
      (_) => http.Response('{"error":"quota"}', 429),
      ['monthly report limit', 'the link you already have will open then'],
    ),
    (
      'the server refuses it for good',
      (_) => http.Response('{"error":"suspended"}', 403),
      ['suspended', 'The link you already have will not work'],
    ),
    (
      'the team must approve it',
      (id) => _made(id, held: true),
      ['Your team must approve'],
    ),
  ]) {
    testWidgets('after the link: $what', (tester) async {
      await sendUntilLink(tester);
      answer.complete(answered);
      await pumpUntil(tester, () => shows(says.last));
      for (final line in says) {
        expect(shows(line), isTrue, reason: line);
      }
      expect(shows('You will see the link here'), isFalse);
    });
  }

  testWidgets('another id: the new link is copied, and it says so', (
    tester,
  ) async {
    await sendUntilLink(tester);
    answer.complete((_) => _made('anotherId'));
    await pumpUntil(tester, () => shows('The link changed'));
    await pumpUntil(tester, () => copies.length > 1);
    expect(copies.last, contains('/r/anotherId#k='));
  });
}
