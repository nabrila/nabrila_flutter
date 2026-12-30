import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:nabrila/src/delivery.dart';
import 'package:nabrila/src/native_api.g.dart';
import 'package:nabrila/src/replay/replay_codec.dart';
import 'package:nabrila/src/report_types.dart';

BasicMessageChannel<Object?> _channel(String method) =>
    BasicMessageChannel<Object?>(
      'dev.flutter.pigeon.nabrila.NabrilaNativeApi.$method',
      NabrilaNativeApi.pigeonChannelCodec,
    );

void main() {
  const codec = ReplayCodec();
  final rgba = Uint8List(4 * 4 * 4);

  testWidgets('iOS is asked for time before the report is made, not after', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final begin = _channel('beginBackground');
    final end = _channel('endBackground');
    final steps = <String>[];
    messenger
      ..setMockDecodedMessageHandler<Object?>(begin, (_) async {
        steps.add('begin');
        return <Object?>[7];
      })
      ..setMockDecodedMessageHandler<Object?>(end, (_) async {
        steps.add('end');
        return <Object?>[null];
      });
    addTearDown(() {
      messenger
        ..setMockDecodedMessageHandler<Object?>(begin, null)
        ..setMockDecodedMessageHandler<Object?>(end, null);
    });
    await tester.runAsync(() async {
      await ReportDelivery(
        client: MockClient((_) async {
          steps.add('upload');
          return http.Response('{"id":"x","keyCustody":"none"}', 201);
        }),
        endpoint: 'https://nabrila.com',
        appKey: 'nbr_test',
        storageDir: () async => null,
      ).send(ReportShipment(), () async {
        steps.add('make');
        return SealedReport(envelope: Uint8List(64), key: Uint8List(32));
      });
      await Future<void>.delayed(Duration.zero);
    });
    expect(steps.take(3), ['begin', 'make', 'upload']);
    // The drain that follows asks for its own; all of it is given back.
    int count(String step) => steps.where((s) => s == step).length;
    expect(count('end'), count('begin'));
  });

  testWidgets('the native side answers: the JPEG comes back', (tester) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final channel = _channel('jpeg');
    List<Object?>? received;
    messenger.setMockDecodedMessageHandler<Object?>(channel, (message) async {
      received = (message as List).cast<Object?>();
      return <Object?>[
        Uint8List.fromList([1, 2, 3]),
      ];
    });
    addTearDown(() => messenger.setMockDecodedMessageHandler(channel, null));
    final jpeg = await tester.runAsync(
      () => codec.jpeg(rgba, 4, 4, quality: 70),
    );
    expect(jpeg, [1, 2, 3]);
    expect(received, [rgba, 4, 4, 70]);
  });

  testWidgets('an encoder that fails gives null, never an error', (
    tester,
  ) async {
    final messenger = tester.binding.defaultBinaryMessenger;
    final channel = _channel('video');
    messenger.setMockDecodedMessageHandler<Object?>(
      channel,
      (_) async => <Object?>['video_failed', 'boom', null],
    );
    addTearDown(() => messenger.setMockDecodedMessageHandler(channel, null));
    expect(await tester.runAsync(() => codec.video([rgba], [0], 4, 4)), isNull);
  });

  testWidgets('without a native side the replay falls back to frames', (
    tester,
  ) async {
    // No handler: the channel is unanswered, as on desktop.
    await tester.runAsync(() async {
      expect(await codec.jpeg(rgba, 4, 4), isNull);
      expect(await codec.video([rgba], [0], 4, 4), isNull);
      expect(await codec.supported(), isTrue);
    });
  });
}
