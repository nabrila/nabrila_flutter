import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/native_api.g.dart';
import 'package:nabrila/src/replay/replay_codec.dart';

BasicMessageChannel<Object?> _channel(String method) =>
    BasicMessageChannel<Object?>(
      'dev.flutter.pigeon.nabrila.NabrilaNativeApi.$method',
      NabrilaNativeApi.pigeonChannelCodec,
    );

void main() {
  const codec = ReplayCodec();
  final rgba = Uint8List(4 * 4 * 4);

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
