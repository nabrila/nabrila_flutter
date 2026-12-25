import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';
import 'package:nabrila/dio.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/network_claims.dart';
import 'package:nabrila/src/network_hook.dart';
import 'package:nabrila/src/runtime.dart';

/// An override of the app, as a QA build that routes through a proxy has.
class _AppOverrides extends HttpOverrides {
  int made = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    made++;
    return super.createHttpClient(context)..userAgent = 'app-agent';
  }
}

void main() {
  late HttpServer server;
  late Uri base;
  late NabrilaRuntime runtime;

  setUpAll(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/redirect':
          await response.redirect(base.replace(path: '/data'));
          return;
        case '/photo.png':
          response.headers.contentType = ContentType('image', 'png');
          response.add([1, 2, 3]);
        case '/missing.png':
          response.statusCode = 404;
          response.headers.contentType = ContentType('image', 'png');
        case '/agent':
          response.write(request.headers.value('user-agent'));
        default:
          response.headers.contentType = ContentType.json;
          response.write('{"ok":true}');
      }
      await response.close();
    });
    base = Uri.parse('http://${server.address.address}:${server.port}');
  });
  tearDownAll(() => server.close(force: true));

  setUp(() {
    runtime = NabrilaRuntime(appKey: 'nbr_test');
    Nabrila.debugSetRuntime(runtime);
    NabrilaHttpOverrides.install();
  });
  tearDown(() {
    NabrilaHttpOverrides.debugUninstall();
    HttpOverrides.global = null;
    Nabrila.debugSetRuntime(null);
  });

  List<Map<String, Object?>> calls() => [
    for (final e in runtime.buffer.toJson())
      if (e['kind'] == 'http') e,
  ];

  test('path arguments cannot change the host or become a scheme', () async {
    final client = HttpClient();
    addTearDown(client.close);
    for (final path in ['10:30/x', '//img/x']) {
      final request = await client.get(base.host, base.port, path);
      final response = await request.close();
      await response.drain<void>();
      expect(calls().last['sanitizedUrl'], request.uri.toString());
    }
  });

  test('closing a request twice gives one response and one event', () async {
    final client = HttpClient();
    addTearDown(client.close);
    final request = await client.getUrl(base);
    final first = request.close();
    final second = request.close();
    expect(await first, same(await second));
    await (await first).drain<void>();
    expect(calls(), hasLength(1));
  });

  test('a body preview keeps the final URL and IO response', () async {
    final client = NabrilaHttpClient(IOClient(), captureBodies: true);
    addTearDown(client.close);
    final response = await client.send(
      http.Request('GET', base.replace(path: '/redirect')),
    );
    await response.stream.drain<void>();
    expect(response, isA<IOStreamedResponse>());
    expect(
      (response as http.BaseResponseWithUrl).url,
      base.replace(path: '/data'),
    );
    expect(calls().single['resBodyPreview'], '{"ok":true}');
  });

  test(
    'a later Dio response rejection does not record a second event',
    () async {
      final dio = Dio()
        ..interceptors.add(NabrilaDioInterceptor())
        ..interceptors.add(
          InterceptorsWrapper(
            onResponse: (response, handler) {
              handler.reject(
                DioException(
                  requestOptions: response.requestOptions,
                  response: response,
                ),
                true,
              );
            },
          ),
        );
      addTearDown(dio.close);
      await expectLater(
        dio.get<Object?>(base.toString()),
        throwsA(isA<DioException>()),
      );
      expect(calls(), hasLength(1));
    },
  );

  test('package:http without a wrapper is recorded', () async {
    final response = await http.get(
      base.replace(path: '/data', query: 'token=abc'),
    );
    expect(response.body, '{"ok":true}');
    final call = calls().single;
    expect(call['method'], 'GET');
    expect(call['statusCode'], 200);
    expect(call['sanitizedUrl'], contains('token=[REDACTED]'));
    expect(call.containsKey('reqHeaders'), isFalse);
  });

  test('Dio without an interceptor is recorded', () async {
    final dio = Dio();
    addTearDown(dio.close);
    final response = await dio.post<Object?>(
      base.replace(path: '/orders').toString(),
      data: {'qty': 1},
    );
    expect(response.statusCode, 200);
    final call = calls().single;
    expect(call['method'], 'POST');
    expect(call['sanitizedUrl'], endsWith('/orders'));
    expect(call['statusCode'], 200);
  });

  test('a call that fails is recorded and the app gets its error', () async {
    final closed = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
    final port = closed.port;
    await closed.close();
    await expectLater(
      http.get(Uri.parse('http://127.0.0.1:$port/down')),
      throwsA(isA<http.ClientException>()),
    );
    final call = calls().single;
    expect(call['statusCode'], isNull);
    expect(call['sanitizedUrl'], endsWith('/down'));
  });

  test('the overrides the app had keep working, once', () async {
    NabrilaHttpOverrides.debugUninstall();
    final app = _AppOverrides();
    HttpOverrides.global = app;
    NabrilaHttpOverrides.install();
    NabrilaHttpOverrides.install();
    final response = await http.get(base.replace(path: '/agent'));
    expect(response.body, 'app-agent');
    expect(app.made, 1);
    expect(calls(), hasLength(1));
  });

  test('overrides the app sets later are chained again', () async {
    final app = _AppOverrides();
    HttpOverrides.global = app;
    // What the frame watch does after the app replaced the hook.
    NabrilaHttpOverrides.install();
    final response = await http.get(base.replace(path: '/agent'));
    expect(response.body, 'app-agent');
    expect(calls(), hasLength(1));
  });

  test('an override that wraps the hook is recorded once', () async {
    final hook = Zone.root.run(() => HttpOverrides.current)!;
    HttpOverrides.global = _Wrapping(hook);
    NabrilaHttpOverrides.install();
    await http.get(base.replace(path: '/data'));
    expect(calls(), hasLength(1));
  });

  test('NabrilaHttpClient records the call once, with its bodies', () async {
    final client = NabrilaHttpClient(http.Client(), captureBodies: true);
    addTearDown(client.close);
    await client.get(base.replace(path: '/data'));
    final call = calls().single;
    expect(call['resBodyPreview'], '{"ok":true}');
  });

  test(
    'NabrilaDioInterceptor records the call once, with its bodies',
    () async {
      final dio = Dio()
        ..interceptors.add(NabrilaDioInterceptor(captureBodies: true));
      addTearDown(dio.close);
      await dio.get<Object?>(base.replace(path: '/data').toString());
      await dio.get<Object?>(base.replace(path: '/data').toString());
      expect(calls(), hasLength(2));
      expect(calls().every((c) => c['resBodyPreview'] != null), isTrue);
      expect(debugPendingClaims, 0);
    },
  );

  test('images that load are left out; a broken one is kept', () async {
    final client = HttpClient()..autoUncompress = false;
    addTearDown(client.close);
    for (final path in ['/photo.png', '/missing.png']) {
      final request = await client.getUrl(base.replace(path: path));
      final response = await request.close();
      await response.drain<void>();
    }
    final call = calls().single;
    expect(call['sanitizedUrl'], endsWith('/missing.png'));
    expect(call['statusCode'], 404);
  });

  test("the SDK's own client is never recorded", () async {
    final client = sdkHttpClient();
    addTearDown(client.close);
    await client.get(base.replace(path: '/data'));
    expect(calls(), isEmpty);
  });

  test('with the SDK off, calls pass through unrecorded', () async {
    Nabrila.debugSetRuntime(null);
    final response = await http.get(base.replace(path: '/data'));
    expect(response.statusCode, 200);
    expect(runtime.buffer.toJson(), isEmpty);
  });

  test('the remote switch turns the capture off', () async {
    runtime.captureNetwork = false;
    await http.get(base.replace(path: '/data'));
    expect(calls(), isEmpty);
  });

  test('a call that began before clearSession is dropped', () async {
    final client = HttpClient();
    addTearDown(client.close);
    final request = await client.getUrl(base.replace(path: '/data'));
    Nabrila.clearSession();
    final response = await request.close();
    await response.drain<void>();
    expect(calls(), isEmpty);
  });

  test('Nabrila.run hooks the network, and network: false leaves it alone', () {
    NabrilaHttpOverrides.debugUninstall();
    HttpOverrides.global = null;
    HttpOverrides? installed() => Zone.root.run(() => HttpOverrides.current);

    Nabrila.run(appKey: 'nbr_x', enabled: true, network: false, app: () {});
    expect(installed(), isNull);

    Nabrila.run(appKey: 'nbr_x', enabled: true, app: () {});
    expect(installed(), isA<NabrilaHttpOverrides>());
  });

  test('a library that wraps the hook keeps the app proxy below it', () async {
    NabrilaHttpOverrides.debugUninstall();
    final proxy = _AppOverrides();
    HttpOverrides.global = proxy;
    NabrilaHttpOverrides.install();
    // A tracing SDK that chains what it found, as Datadog does.
    final tracer = _Tracer(Zone.root.run(() => HttpOverrides.current));
    HttpOverrides.global = tracer;
    // The frame watch puts the hook in front again.
    NabrilaHttpOverrides.install();
    final response = await http.get(base.replace(path: '/agent'));
    expect(response.body, 'app-agent');
    expect(proxy.made, 1);
    expect(tracer.made, 1);
    expect(calls(), hasLength(1));
  });

  test('the hook stops taking turns with a library that does the same', () {
    for (var frame = 0; frame < 20; frame++) {
      // That library puts itself in front on every frame…
      HttpOverrides.global = _Tracer(
        Zone.root.run(() => HttpOverrides.current),
      );
      // …and so does the hook, a few times only.
      NabrilaHttpOverrides.install();
    }
    expect(NabrilaHttpOverrides.debugRechains, 3);
    expect(Zone.root.run(() => HttpOverrides.current), isA<_Tracer>());
  });

  test(
    'a member of HttpClient the SDK does not know takes the hook out',
    () async {
      final client = HttpClient();
      addTearDown(client.close);
      expect(
        () => (client as dynamic).aMemberFromTheFuture(),
        throwsNoSuchMethodError,
      );
      expect(NabrilaHttpOverrides.active, isFalse);
      expect(
        Zone.root.run(() => HttpOverrides.current),
        isNot(isA<NabrilaHttpOverrides>()),
      );
      NabrilaHttpOverrides.install();
      expect(
        Zone.root.run(() => HttpOverrides.current),
        isNot(isA<NabrilaHttpOverrides>()),
      );
      await http.get(base.replace(path: '/data'));
      expect(calls(), isEmpty);
    },
  );
}

/// An app's override that builds on the one it found.
class _Wrapping extends HttpOverrides {
  _Wrapping(this.found);

  final HttpOverrides found;

  @override
  HttpClient createHttpClient(SecurityContext? context) =>
      found.createHttpClient(context);
}

/// A tracing SDK's override: it chains the one it found, as Datadog's
/// `DatadogTrackingHttpOverrides` does with `existingOverrides`.
class _Tracer extends HttpOverrides {
  _Tracer(this.existing);

  final HttpOverrides? existing;
  int made = 0;

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    made++;
    return existing?.createHttpClient(context) ??
        super.createHttpClient(context);
  }
}
