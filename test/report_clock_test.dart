import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/nabrila.dart';

import 'support/open_envelope.dart';
import 'support/replay_rig.dart';

// Everything in a report counts its time from one instant: events, pictures,
// movement and measures. When the recording begins before the first event,
// from the recording: those pictures used to pile up at zero, and the viewer
// showed one of them.

void main() {
  tearDown(() => Nabrila.debugSetRuntime(null));

  testWidgets('a report whose video begins before the first event', (
    tester,
  ) async {
    late Uint8List body;
    String? link;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        link = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );

    final count = ValueNotifier(0);
    final rig = ReplayRig(tester);
    await rig.open(
      Scaffold(
        body: ValueListenableBuilder(
          valueListenable: count,
          builder: (_, n, _) =>
              TextButton(onPressed: () => count.value++, child: Text('Tap $n')),
        ),
      ),
      client: MockClient((request) async {
        if (request.url.path == '/api/v1/config') {
          return http.Response('{}', 200);
        }
        body = request.bodyBytes;
        return http.Response('{"id":"rep1","keyCustody":"none"}', 201);
      }),
    );
    // Only what follows: the app opened long ago.
    rig.runtime.buffer.clear();
    rig.recorder.clear();
    for (var i = 0; i < 3; i++) {
      count.value += 10;
      await rig.play(1200);
    }
    final first = rig.recorder.frames.first.at;
    await tester.tap(find.text('Tap 30'));
    final tapped = tester.binding.clock.now();
    await rig.play(600);
    final taken = [
      for (final f in rig.recorder.frames)
        f.at.difference(first).inMilliseconds,
    ];
    expect(taken.where((t) => t < 3000).length, greaterThan(2));

    Future<void> until(Finder what) => tester.runAsync(() async {
      for (var i = 0; i < 200 && what.evaluate().isEmpty; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      expect(what, findsWidgets);
    });
    await tester.tap(find.byIcon(Icons.bug_report_outlined));
    await until(find.text('Next'));
    await tester.tap(find.text('Next'));
    await tester.pump();
    await tester.tap(find.text('Send'));
    await until(find.text('Report ready'));
    await until(find.text('The link is on your clipboard.'));

    final key = base64Url.decode(base64Url.normalize(link!.split('#k=').last));
    final opened = await tester.runAsync(() => openEnvelope(body, key));
    final manifest = opened!.manifest;
    final replay = manifest['replay']! as Map<String, Object?>;
    final frames = (replay['frames']! as List).cast<Map<String, Object?>>();
    expect([for (final f in frames) f['tMs']], taken);

    final tap = (manifest['events']! as List)
        .cast<Map<String, Object?>>()
        .first;
    expect(tap['kind'], 'tap');
    expect(tap['tMs'], tapped.difference(first).inMilliseconds);
    final finger = ((replay['motion']! as Map)['touches']! as List).first;
    expect((finger as List).first, closeTo(tap['tMs']! as int, 1));
  });
}
