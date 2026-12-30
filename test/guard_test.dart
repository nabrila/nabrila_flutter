import 'dart:async';
import 'dart:io';
import 'dart:ui';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:material_ui/material_ui.dart';
import 'package:nabrila/dio.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/events.dart';
import 'package:nabrila/src/guard.dart';
import 'package:nabrila/src/runtime.dart';
import 'package:nabrila/src/watched_call.dart';
import 'package:nabrila/src/shake.dart';

// T-50: an error of the SDK never reaches the app, and five of them turn the
// SDK off until the next start.

/// A runtime whose recording fails on demand: a bug of the SDK.
class _Faulty extends NabrilaRuntime {
  _Faulty({super.storageDir, super.client}) : super(appKey: 'nbr_test');

  bool fail = true;
  int calls = 0;

  T _maybe<T>(T Function() ok) {
    calls++;
    if (fail) throw StateError('bug in the SDK');
    return ok();
  }

  @override
  RecordedEvent recordTap({
    required double? xNorm,
    required double? yNorm,
    required String? targetHint,
  }) => _maybe(
    () => super.recordTap(xNorm: xNorm, yNorm: yNorm, targetHint: targetHint),
  );

  @override
  void recordNavigation({
    required String action,
    required String? fromRoute,
    required String toRoute,
    bool painted = false,
  }) => _maybe(
    () => super.recordNavigation(
      action: action,
      fromRoute: fromRoute,
      toRoute: toRoute,
      painted: painted,
    ),
  );

  @override
  void recordLog(String level, String message, [String? stackTrace]) =>
      _maybe(() => super.recordLog(level, message, stackTrace));

  @override
  void recordPrint(String line) => _maybe(() => super.recordPrint(line));

  @override
  RecordedEvent? recordHttp({
    required String method,
    required Uri url,
    required int? statusCode,
    required Duration duration,
    int? reqBytes,
    int? resBytes,
    bool captureBodies = false,
    Map<String, Iterable<String>>? reqHeaders,
    Map<String, Iterable<String>>? resHeaders,
    Object? reqBody,
    Object? resBody,
    int? startedIn,
    WatchedCall? call,
  }) => _maybe(
    () => super.recordHttp(
      method: method,
      url: url,
      statusCode: statusCode,
      duration: duration,
    ),
  );

  @override
  void clearSession() => _maybe(super.clearSession);

  @override
  void setContext(String key, Object? value) =>
      _maybe(() => super.setContext(key, value));

  @override
  DateTime now() => fail ? throw StateError('clock bug') : super.now();
}

class _OkAdapter implements HttpClientAdapter {
  _OkAdapter({this.error});

  final DioException Function(RequestOptions options)? error;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<List<int>>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final failure = error;
    if (failure != null) throw failure(options);
    return ResponseBody.fromString(
      '{"ok":true}',
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

final _bug = find.byIcon(Icons.bug_report_outlined);

void main() {
  late _Faulty runtime;
  late Directory dir;

  setUp(() {
    SdkGuard.restart();
    dir = Directory.systemTemp.createTempSync('nabrila-guard-test');
    runtime = _Faulty(storageDir: () async => dir);
    Nabrila.debugSetRuntime(runtime);
  });
  tearDown(() {
    Nabrila.debugSetRuntime(null);
    SdkGuard.restart();
    dir.deleteSync(recursive: true);
  });

  group('the guard', () {
    test('catches, counts and never rethrows', () {
      expect(SdkGuard.run('x', () => throw StateError('a')), isNull);
      expect(SdkGuard.errors, 1);
      expect(SdkGuard.run('x', () => 7), 7);
      expect(SdkGuard.isOff, isFalse);
    });

    test('async work never fails either', () async {
      final value = await SdkGuard.runAsync<int>(
        'x',
        () async => throw StateError('a'),
      );
      expect(value, isNull);
      expect(SdkGuard.errors, 1);
    });

    test('five internal errors turn the SDK off until the next start', () {
      expect(Nabrila.isEnabled, isTrue);
      for (var i = 0; i < SdkGuard.maxInternalErrors - 1; i++) {
        SdkGuard.run('x', () => throw StateError('a'));
        expect(Nabrila.isEnabled, isTrue, reason: 'error ${i + 1}');
      }
      SdkGuard.run('x', () => throw StateError('a'));
      expect(SdkGuard.isOff, isTrue);
      expect(Nabrila.isEnabled, isFalse);
      expect(NabrilaRuntime.current, isNull);
      // Off: even sound work does not run.
      var ran = false;
      SdkGuard.run('x', () => ran = true);
      expect(ran, isFalse);

      // The next start begins clean.
      SdkGuard.restart();
      expect(SdkGuard.isOff, isFalse);
      expect(Nabrila.isEnabled, isTrue);
    });
  });

  group('every entry point survives a bug of the SDK', () {
    test('the static API', () {
      Nabrila.clearSession();
      Nabrila.setContext('plan', 'pro');
      Nabrila.clearContext();
      expect(Nabrila.navigatorObserver, isNotNull);
      expect(SdkGuard.errors, 2);
    });

    test('the navigator observer', () {
      final observer = Nabrila.navigatorObserver;
      Route<void> route(String name) => PageRouteBuilder<void>(
        settings: RouteSettings(name: name),
        pageBuilder: (_, _, _) => const SizedBox(),
      );
      observer
        ..didPush(route('/a'), null)
        ..didPop(route('/a'), route('/b'))
        ..didReplace(newRoute: route('/c'), oldRoute: route('/a'));
      expect(runtime.calls, 3);
      expect(SdkGuard.errors, 3);
    });

    test('the Dio interceptor passes the app\'s call through', () async {
      final dio = Dio()
        ..httpClientAdapter = _OkAdapter()
        ..interceptors.add(NabrilaDioInterceptor());
      final response = await dio.get<Object?>('https://api.example.com/x');
      expect(response.statusCode, 200);
      expect(runtime.calls, greaterThan(0));
      expect(SdkGuard.errors, greaterThan(0));
    });

    test(
      'the Dio interceptor hands over the app\'s own error as it is',
      () async {
        DioException boom(RequestOptions options) => DioException(
          requestOptions: options,
          type: DioExceptionType.connectionError,
          message: 'the app\'s failure',
        );
        final dio = Dio()
          ..httpClientAdapter = _OkAdapter(error: boom)
          ..interceptors.add(NabrilaDioInterceptor());
        await expectLater(
          dio.get<Object?>('https://api.example.com/x'),
          throwsA(
            isA<DioException>().having(
              (e) => e.message,
              'message',
              'the app\'s failure',
            ),
          ),
        );
        expect(SdkGuard.errors, greaterThan(0));
      },
    );

    test('the http client returns the app\'s response', () async {
      final client = NabrilaHttpClient(
        MockClient((_) async => http.Response('hello', 200)),
      );
      final response = await client.get(Uri.parse('https://x.test/'));
      expect(response.body, 'hello');
      expect(SdkGuard.errors, 1);
    });

    test('the http client rethrows the app\'s own failure', () async {
      final client = NabrilaHttpClient(
        MockClient((_) async => throw const SocketException('the app\'s')),
      );
      await expectLater(
        client.get(Uri.parse('https://x.test/')),
        throwsA(isA<SocketException>()),
      );
    });

    testWidgets('the scope: taps, shake, lifecycle and the button', (
      tester,
    ) async {
      final shakes = StreamController<Object?>.broadcast();
      ShakeTrigger.debugShakes = shakes.stream;
      addTearDown(() {
        ShakeTrigger.debugShakes = null;
        unawaited(shakes.close());
      });
      var taps = 0;
      await tester.pumpWidget(
        NabrilaScope(
          child: MaterialApp(
            home: Scaffold(
              body: Center(
                child: ElevatedButton(
                  onPressed: () => taps++,
                  child: const Text('Pay'),
                ),
              ),
            ),
          ),
        ),
      );
      expect(_bug, findsOneWidget);
      await tester.tap(find.text('Pay'));
      await tester.pump();
      // The app's own handler ran: the SDK's bug did not touch it.
      expect(taps, 1);
      expect(SdkGuard.errors, 1);

      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
        AppLifecycleState.hidden,
        AppLifecycleState.inactive,
        AppLifecycleState.resumed,
      ]) {
        tester.binding.handleAppLifecycleStateChanged(state);
      }
      shakes.add(null);
      await tester.pump();
      expect(tester.takeException(), isNull);
      // The button still works for the person.
      await tester.tap(find.text('Pay'));
      expect(taps, 2);
    });

    testWidgets('the scope: the back button is left to the app', (
      tester,
    ) async {
      await tester.pumpWidget(
        const NabrilaScope(child: MaterialApp(home: Scaffold())),
      );
      await tester.binding.handlePopRoute();
      expect(tester.takeException(), isNull);
    });

    testWidgets('the print and the error handlers: the app\'s own go through', (
      tester,
    ) async {
      final originalFlutter = FlutterError.onError;
      final originalPlatform = PlatformDispatcher.instance.onError;
      final seenByFlutter = <String>[];
      final seenByPlatform = <Object>[];
      FlutterError.onError = (d) => seenByFlutter.add(d.exceptionAsString());
      PlatformDispatcher.instance.onError = (error, stack) {
        seenByPlatform.add(error);
        return true;
      };
      addTearDown(() {
        FlutterError.onError = originalFlutter;
        PlatformDispatcher.instance.onError = originalPlatform;
      });
      // `run` builds its own runtime; the faulty one replaces it.
      final faulty = _Faulty(storageDir: () async => dir);
      Nabrila.run(
        appKey: 'nbr_x',
        enabled: true,
        app: () {
          Nabrila.debugSetRuntime(faulty);
          // ignore: avoid_print
          print('a line of the app');
        },
      );
      FlutterError.onError!(FlutterErrorDetails(exception: Exception('boom')));
      final handled = PlatformDispatcher.instance.onError!(
        StateError('bad'),
        StackTrace.empty,
      );
      // What the app's chained handlers said and returned is untouched.
      FlutterError.onError = originalFlutter;
      PlatformDispatcher.instance.onError = originalPlatform;
      expect(seenByFlutter.single, contains('boom'));
      expect(seenByPlatform.single, isA<StateError>());
      expect(handled, isTrue);
      expect(faulty.calls, 3);
      expect(SdkGuard.errors, greaterThanOrEqualTo(2));
    });

    test('an error the app throws from its handler is still its own', () {
      final originalFlutter = FlutterError.onError;
      addTearDown(() => FlutterError.onError = originalFlutter);
      FlutterError.onError = (_) => throw StateError('the app\'s handler');
      Nabrila.run(appKey: 'nbr_x', enabled: true, app: () {});
      expect(
        () => FlutterError.onError!(
          FlutterErrorDetails(exception: Exception('x')),
        ),
        throwsA(
          isA<StateError>().having(
            (e) => e.message,
            'message',
            'the app\'s handler',
          ),
        ),
      );
    });
  });

  group('after five internal errors', () {
    testWidgets('no button, no recording, interceptors pass, no uploads', (
      tester,
    ) async {
      var uploads = 0;
      final quiet = _Faulty(
        storageDir: () async => dir,
        client: MockClient((request) async {
          if (request.url.path != '/api/v1/config') uploads++;
          return http.Response('{}', 200);
        }),
      )..fail = false;
      Nabrila.debugSetRuntime(quiet);
      await tester.pumpWidget(
        const NabrilaScope(
          child: MaterialApp(home: Scaffold(body: Text('The app'))),
        ),
      );
      expect(_bug, findsOneWidget);

      for (var i = 0; i < SdkGuard.maxInternalErrors; i++) {
        SdkGuard.run('forced', () => throw StateError('bug'));
      }
      await tester.pump();
      await tester.pump();

      expect(SdkGuard.isOff, isTrue);
      expect(_bug, findsNothing);
      // The app's tree stays; only the SDK's parts go.
      expect(find.text('The app'), findsOneWidget);
      expect(Nabrila.isEnabled, isFalse);

      // Interceptors pass straight through, recording nothing.
      final before = quiet.buffer.length;
      final dio = Dio()
        ..httpClientAdapter = _OkAdapter()
        ..interceptors.add(NabrilaDioInterceptor());
      final client = NabrilaHttpClient(
        MockClient((_) async => http.Response('ok', 200)),
      );
      await tester.runAsync(() async {
        expect((await dio.get<Object?>('https://x.test/')).statusCode, 200);
        expect((await client.get(Uri.parse('https://x.test/'))).body, 'ok');
      });
      Nabrila.navigatorObserver.didPush(
        PageRouteBuilder<void>(
          settings: const RouteSettings(name: '/z'),
          pageBuilder: (_, _, _) => const SizedBox(),
        ),
        null,
      );
      expect(quiet.buffer.length, before);
      expect(uploads, 0);
    });
  });
}
