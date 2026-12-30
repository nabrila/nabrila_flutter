import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/annotations.dart';
import 'package:nabrila/src/capture.dart';
import 'package:nabrila/src/runtime.dart';

void _restoreHooksAfterTest() {
  final originalFlutter = FlutterError.onError;
  final originalPlatform = PlatformDispatcher.instance.onError;
  addTearDown(() {
    FlutterError.onError = originalFlutter;
    PlatformDispatcher.instance.onError = originalPlatform;
  });
}

void main() {
  tearDown(() => Nabrila.debugSetRuntime(null));

  test('run with enabled false only calls the app', () {
    var called = 0;
    Nabrila.run(appKey: 'nbr_x', enabled: false, app: () => called++);
    expect(called, 1);
    expect(Nabrila.isEnabled, isFalse);
    expect(NabrilaRuntime.current, isNull);
  });

  testWidgets('run with enabled true captures print and chains error hooks', (
    tester,
  ) async {
    _restoreHooksAfterTest();
    final seenByFlutter = <String>[];
    final seenByPlatform = <Object>[];
    FlutterError.onError = (details) =>
        seenByFlutter.add(details.exceptionAsString());
    PlatformDispatcher.instance.onError = (error, stack) {
      seenByPlatform.add(error);
      return true;
    };

    Nabrila.run(
      appKey: 'nbr_x',
      enabled: true,
      app: () {
        // ignore: avoid_print
        print('hello from the app');
        debugPrint('hello from debugPrint');
      },
    );
    final runtime = NabrilaRuntime.current!;
    final logs = runtime.buffer.toJson();
    // Printed in the same run, the two lines are one console event.
    expect(
      logs.map((e) => e['message']),
      contains('hello from the app\nhello from debugPrint'),
    );

    FlutterError.onError!(FlutterErrorDetails(exception: Exception('boom')));
    expect(seenByFlutter.single, contains('boom'));
    expect(
      PlatformDispatcher.instance.onError!(StateError('bad'), StackTrace.empty),
      isTrue,
    );
    expect(seenByPlatform.single, isA<StateError>());
    final errors = runtime.buffer.toJson().where((e) => e['level'] == 'error');
    expect(errors.length, 2);
  });

  testWidgets('a chained platform hook records a root zone error once', (
    tester,
  ) async {
    _restoreHooksAfterTest();
    final dispatcher = PlatformDispatcher.instance;
    var called = 0;
    dispatcher.onError = (error, stack) {
      called++;
      return true;
    };
    late Zone sdk;
    Zone.root.run(
      () => Nabrila.run(
        appKey: 'nbr_x',
        enabled: true,
        app: () {
          final previous = dispatcher.onError!;
          dispatcher.onError = (error, stack) => previous(error, stack);
          sdk = Zone.current;
        },
      ),
    );
    sdk.handleUncaughtError(StateError('root error'), StackTrace.empty);
    expect(called, 1);
    expect(
      NabrilaRuntime.current!.buffer.toJson().where(
        (e) => e['level'] == 'error',
      ),
      hasLength(1),
    );
  });

  testWidgets('an uncaught error reaches the app zone once (Astra #31)', (
    tester,
  ) async {
    _restoreHooksAfterTest();
    final caught = <Object>[];
    runZonedGuarded(
      () => Nabrila.run(
        appKey: 'nbr_x',
        enabled: true,
        app: () => unawaited(Future<void>.error(StateError('boot'))),
      ),
      (error, _) => caught.add(error),
    );
    await tester.pump();
    expect(caught, hasLength(1));
    final errors = NabrilaRuntime.current!.buffer.toJson().where(
      (e) => e['level'] == 'error',
    );
    expect(errors.single['message'], contains('boot'));
  });

  testWidgets('binding and app share the SDK zone; onError gets errors once', (
    tester,
  ) async {
    _restoreHooksAfterTest();
    Zone? bindingZone;
    Zone? appZone;
    final caughtOutside = <Object>[];
    final caught = <Object>[];
    runZonedGuarded(
      () => Nabrila.run(
        appKey: 'nbr_x',
        enabled: true,
        binding: () {
          bindingZone = Zone.current;
          return WidgetsFlutterBinding.ensureInitialized();
        },
        onError: (error, _) => caught.add(error),
        app: () {
          appZone = Zone.current;
          unawaited(Future<void>.error(StateError('boot')));
        },
      ),
      (error, _) => caughtOutside.add(error),
    );
    await tester.pump();
    expect(bindingZone, isNotNull);
    expect(identical(bindingZone, appZone), isTrue);
    expect(caught.single, isA<StateError>());
    expect(caughtOutside, isEmpty, reason: 'onError replaces the outer zone');
    final errors = NabrilaRuntime.current!.buffer.toJson().where(
      (e) => e['level'] == 'error',
    );
    expect(errors.single['message'], contains('boot'));
  });

  testWidgets('disabled with binding and onError starts the app alike', (
    tester,
  ) async {
    final steps = <String>[];
    final caught = <Object>[];
    Zone? bindingZone;
    Zone? appZone;
    final outer = Zone.current;
    Nabrila.run(
      appKey: 'nbr_x',
      enabled: false,
      binding: () {
        steps.add('binding');
        bindingZone = Zone.current;
        return WidgetsFlutterBinding.ensureInitialized();
      },
      onError: (error, _) => caught.add(error),
      app: () {
        steps.add('app');
        appZone = Zone.current;
        unawaited(Future<void>.error(StateError('boot')));
      },
    );
    await tester.pump();
    expect(steps, ['binding', 'app']);
    expect(identical(bindingZone, appZone), isTrue);
    expect(identical(appZone, outer), isFalse, reason: 'a guarded zone');
    expect(caught.single, isA<StateError>());
    expect(Nabrila.isEnabled, isFalse);
  });

  testWidgets('an app that sets FlutterError.onError is chained (CL-23)', (
    tester,
  ) async {
    _restoreHooksAfterTest();
    final seenByApp = <String>[];
    // The test framework's own handler would fail the test.
    FlutterError.onError = (_) {};
    Nabrila.run(
      appKey: 'nbr_x',
      enabled: true,
      // Replaces the SDK's handler without calling it.
      app: () =>
          FlutterError.onError = (details) =>
              seenByApp.add(details.exceptionAsString()),
    );
    FlutterError.onError!(FlutterErrorDetails(exception: Exception('late')));
    expect(seenByApp.single, contains('late'));
    final errors = NabrilaRuntime.current!.buffer.toJson().where(
      (e) => e['level'] == 'error',
    );
    expect(errors.single['message'], contains('late'));
  });

  testWidgets('the capture paints a solid NabrilaMask as one block', (
    tester,
  ) async {
    final key = GlobalKey();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: RepaintBoundary(
          key: key,
          child: const Align(
            alignment: Alignment.topLeft,
            child: NabrilaMask.solid(
              child: SizedBox(
                width: 100,
                height: 100,
                child: ColoredBox(color: Color(0xFF00FF00)),
              ),
            ),
          ),
        ),
      ),
    );
    final boundary =
        key.currentContext!.findRenderObject()! as RenderRepaintBoundary;

    await tester.runAsync(() async {
      final capturing = captureBoundary(
        boundary,
        1,
        root: key.currentContext! as Element,
      );
      for (var i = 0; i < 5; i++) {
        await tester.pump();
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
      final capture = (await capturing)!;
      final rgba = (await capture.image.toByteData())!.getUint32(0);
      expect(rgba, 0xE5E7EBFF, reason: 'mask exported as a neutral block');
      capture.dispose();
    });
    // Outside a capture the child paints normally.
    await tester.pump();
    final normal = await tester.runAsync(() async {
      final image = await boundary.toImage();
      final data = await image.toByteData();
      return data!.getUint32(0);
    });
    expect(normal, 0x00FF00FF);
  });

  test('annotations are drawn into a PNG within the size cap', () async {
    final recorder = PictureRecorder();
    Canvas(recorder).drawRect(
      const Rect.fromLTWH(0, 0, 100, 200),
      Paint()..color = const Color(0xFFFFFFFF),
    );
    final base = await recorder.endRecording().toImage(100, 200);
    final png = await composeAnnotated(base, [
      Stroke(const [Offset(0.1, 0.1), Offset(0.9, 0.9)]),
      Block(const Rect.fromLTRB(0.5, 0.0, 1.0, 0.5)),
    ]);
    expect(png, isNotNull);
    expect(png!.bytes.length, lessThanOrEqualTo(maxPngBytes));
    expect(png.bytes.sublist(0, 4), [0x89, 0x50, 0x4e, 0x47]);
  });
}
