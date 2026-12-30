import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/src/done_step.dart';
import 'package:nabrila/src/flow_style.dart';
import 'package:nabrila/src/l10n.dart';
import 'package:nabrila/src/native_api.g.dart';

// The screen after a report goes out: the link is copied on its own, the
// mark plays once and taps the phone, and nothing overflows.

const _link = 'https://nabrila.com/r/rep1#k=SarKsecretKeyValue';

/// Answers the platform channel: records copies and taps of the phone, and
/// refuses the clipboard while [refuse] says so.
class _Platform {
  final copies = <String>[];
  final haptics = <String?>[];
  bool refuse = false;

  void install(WidgetTester tester) {
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      switch (call.method) {
        case 'Clipboard.setData':
          if (refuse) throw PlatformException(code: 'denied');
          copies.add((call.arguments as Map)['text'] as String);
        case 'HapticFeedback.vibrate':
          haptics.add(call.arguments as String?);
      }
      return null;
    });
    // No native side here: the sensitive copy says it could not, so the
    // plain clipboard takes the link.
    final sensitive = BasicMessageChannel<Object?>(
      'dev.flutter.pigeon.nabrila.NabrilaNativeApi.copySensitive',
      NabrilaNativeApi.pigeonChannelCodec,
    );
    messenger.setMockDecodedMessageHandler<Object?>(
      sensitive,
      (_) async => <Object?>[false],
    );
    addTearDown(() {
      messenger
        ..setMockMethodCallHandler(SystemChannels.platform, null)
        ..setMockDecodedMessageHandler<Object?>(sensitive, null);
    });
  }
}

const _copiedLine = 'The link is on your clipboard.';

/// Whether the line saying the link is copied can be seen.
bool _saysCopied(WidgetTester tester) {
  final line = find.text(_copiedLine);
  if (line.evaluate().isEmpty) return false;
  final fade = find.ancestor(of: line, matching: find.byType(AnimatedOpacity));
  return tester.widget<AnimatedOpacity>(fade).opacity == 1;
}

Widget _screen({
  Locale locale = const Locale('en'),
  VoidCallback? onClose,
  bool keyCustodyFailed = false,
  bool arrived = true,
  bool changed = false,
  String link = _link,
}) => MaterialApp(
  theme: flowTheme(),
  home: Scaffold(
    body: SafeArea(
      child: DoneStep(
        link: link,
        arrived: arrived,
        changed: changed,
        strings: NabrilaStrings.forLocale(locale),
        onClose: onClose ?? () {},
        keyCustodyFailed: keyCustodyFailed,
      ),
    ),
  ),
);

void main() {
  testWidgets('copies the link on its own and never shows it', (tester) async {
    final platform = _Platform()..install(tester);
    var closed = false;
    await tester.pumpWidget(_screen(onClose: () => closed = true));
    await tester.pumpAndSettle();

    expect(platform.copies, [_link]);
    expect(find.text('Report ready'), findsOneWidget);
    expect(_saysCopied(tester), isTrue);
    expect(find.textContaining('#k='), findsNothing);
    expect(find.text('Copy link'), findsNothing);
    expect(find.text('Share'), findsOneWidget);
    // One tap of the phone when the check closes, not one per frame.
    expect(platform.haptics, hasLength(1));

    await tester.tap(find.text('Close'));
    expect(closed, isTrue);
  });

  testWidgets('a refused clipboard offers Copy link instead', (tester) async {
    final platform = _Platform()
      ..refuse = true
      ..install(tester);
    await tester.pumpWidget(_screen());
    await tester.pumpAndSettle();

    expect(_saysCopied(tester), isFalse);
    platform.refuse = false;
    await tester.tap(find.text('Copy link'));
    await tester.pumpAndSettle();
    expect(platform.copies, [_link]);
    expect(_saysCopied(tester), isTrue);
  });

  testWidgets('while it is being sent the link is there and the check waits', (
    tester,
  ) async {
    final platform = _Platform()..install(tester);
    await tester.pumpWidget(_screen(arrived: false));
    await tester.pump(const Duration(seconds: 2));
    expect(platform.copies, [_link]);
    expect(find.text('Sending…'), findsOneWidget);
    expect(find.textContaining('still being sent'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(platform.haptics, isEmpty);

    await tester.pumpWidget(_screen());
    await tester.pumpAndSettle();
    expect(find.text('Report ready'), findsOneWidget);
    expect(find.textContaining('still being sent'), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(platform.haptics, hasLength(1));
    // The same link: it is not copied over what they copied since.
    expect(platform.copies, [_link]);
  });

  testWidgets('another link is copied again, and says so', (tester) async {
    final platform = _Platform()..install(tester);
    await tester.pumpWidget(_screen(arrived: false));
    await tester.pump(const Duration(seconds: 1));
    const other = 'https://nabrila.com/r/rep2#k=SarKsecretKeyValue';
    await tester.pumpWidget(_screen(link: other, changed: true));
    await tester.pumpAndSettle();
    expect(platform.copies, [_link, other]);
    expect(find.textContaining('The link changed'), findsOneWidget);
  });

  testWidgets('with animations off the mark is drawn at once', (tester) async {
    _Platform().install(tester);
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: _screen(),
      ),
    );
    await tester.pump();
    await tester.pump();
    expect(tester.hasRunningAnimations, isFalse);
  });

  for (final locale in const [Locale('es'), Locale('pt'), Locale('en')]) {
    testWidgets('a 320 pt phone at 200 % text in $locale: nothing overflows', (
      tester,
    ) async {
      _Platform().install(tester);
      tester.view
        ..physicalSize = const Size(320, 568)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(
        MediaQuery(
          data: const MediaQueryData(
            size: Size(320, 568),
            textScaler: TextScaler.linear(2),
          ),
          child: _screen(locale: locale, keyCustodyFailed: true),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      // The buttons are reachable by scrolling.
      await tester.scrollUntilVisible(
        find.byType(TextButton).last,
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(find.byType(FilledButton), findsOneWidget);
    });

    testWidgets('and while it is being sent, in $locale', (tester) async {
      _Platform().install(tester);
      tester.view
        ..physicalSize = const Size(320, 568)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      for (final (arrived, changed) in [(false, false), (true, true)]) {
        await tester.pumpWidget(
          MediaQuery(
            data: const MediaQueryData(
              size: Size(320, 568),
              textScaler: TextScaler.linear(2),
            ),
            child: _screen(locale: locale, arrived: arrived, changed: changed),
          ),
        );
        await tester.pump(const Duration(seconds: 2));
        expect(tester.takeException(), isNull);
      }
    });
  }
}
