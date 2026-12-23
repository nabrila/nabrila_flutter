import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:nabrila/dio.dart';
import 'package:nabrila/nabrila.dart';
import 'package:nabrila/src/network_hook.dart';
import 'package:nabrila/src/runtime.dart';

/// What a body takes to come after its headers.
const Duration _rest = Duration(milliseconds: 250);

void main() {
  late HttpServer server;
  late Uri base;
  late NabrilaRuntime runtime;
  final held = <HttpResponse>[];

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((request) async {
      final response = request.response;
      switch (request.uri.path) {
        case '/never':
          return held.add(response);
        case '/slow-body' || '/half' || '/slow.png':
          response.headers.contentType = request.uri.path.endsWith('.png')
              ? ContentType('image', 'png')
              : ContentType.json;
          response.bufferOutput = false;
          response.write('[1,');
          await response.flush();
          if (request.uri.path == '/half') return held.add(response);
          await Future<void>.delayed(_rest);
          response.write('2]');
        case '/stream':
          response.headers.contentType = ContentType('text', 'event-stream');
          response.bufferOutput = false;
          response.write('data: 1\n\n');
          await response.flush();
          return held.add(response);
        default:
          response.headers.contentType = ContentType.json;
          response.write('{"ok":true}');
      }
      await response.close();
    });
    base = Uri.parse('http://${server.address.address}:${server.port}');
    runtime = NabrilaRuntime(appKey: 'nbr_test');
    Nabrila.debugSetRuntime(runtime);
    NabrilaHttpOverrides.install();
  });
  tearDown(() async {
    NabrilaHttpOverrides.debugUninstall();
    HttpOverrides.global = null;
    Nabrila.debugSetRuntime(null);
    held.clear();
    await server.close(force: true);
  });

  Uri at(String path) => base.replace(path: path);

  List<Map<String, Object?>> calls([List<Map<String, Object?>>? events]) => [
    for (final e in events ?? runtime.buffer.toJson())
      if (e['kind'] == 'http') e,
  ];

  /// What a report opened now would carry.
  List<Map<String, Object?>> reported() =>
      calls(runtime.freezeEvents().toJson());

  Future<void> wait(int ms) => Future<void>.delayed(Duration(milliseconds: ms));

  final ways = <String, Future<String> Function(Uri url)>{
    'package:http': (url) async => (await http.get(url)).body,
    'NabrilaHttpClient': (url) async {
      final client = NabrilaHttpClient(http.Client(), captureBodies: true);
      try {
        return (await client.get(url)).body;
      } finally {
        client.close();
      }
    },
    'dart:io': (url) async {
      final client = HttpClient();
      try {
        final response = await (await client.getUrl(url)).close();
        return await response.transform(utf8.decoder).join();
      } finally {
        client.close();
      }
    },
    'Dio': (url) async {
      final dio = Dio();
      try {
        return (await dio.getUri<String>(url)).data!;
      } finally {
        dio.close();
      }
    },
    'Dio with the interceptor': (url) async {
      final dio = Dio()..interceptors.add(NabrilaDioInterceptor());
      try {
        return (await dio.getUri<String>(url)).data!;
      } finally {
        dio.close();
      }
    },
  };

  for (final MapEntry(key: way, value: get) in ways.entries) {
    group(way, () {
      test('a call lasts until its body has arrived', () async {
        final start = runtime.now();
        expect(await get(at('/slow-body')), '[1,2]');
        final call = calls().single;
        expect(call['statusCode'], 200);
        expect(call['durationMs'], greaterThanOrEqualTo(_rest.inMilliseconds));
        expect(call.containsKey('pending'), isFalse);
        // It happened when the app had it all, not when it began to come.
        final event = runtime.buffer.snapshot().single;
        final after = event.at.difference(start).inMilliseconds;
        expect(after, greaterThanOrEqualTo(_rest.inMilliseconds - 5));
        expect(runtime.onTheWay, isEmpty);
      });

      test('one with no answer yet is in the report, and only there', () async {
        final failed = expectLater(get(at('/never')), throwsA(anything));
        await wait(1100);
        expect(calls(), isEmpty);
        final call = reported().single;
        expect(call['sanitizedUrl'], endsWith('/never'));
        expect(call['pending'], isTrue);
        expect(call.containsKey('statusCode'), isFalse);
        expect(call['durationMs'], inInclusiveRange(1000, 3000));
        await server.close(force: true);
        await failed;
        // Now it failed, and it is told as any other.
        final broken = calls().single;
        expect(broken.containsKey('pending'), isFalse);
        expect(broken.containsKey('statusCode'), isFalse);
        expect(reported(), hasLength(1));
        expect(runtime.onTheWay, isEmpty);
      });
    });
  }

  test('an answer that never ends is told with what is known of it', () async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final response = await (await client.getUrl(at('/half'))).close();
    final read = response.listen((_) {});
    await wait(1100);
    expect(calls().single['durationMs'], lessThan(1000));
    final call = reported().single;
    expect(call['statusCode'], 200);
    expect(call['pending'], isTrue);
    expect(call['durationMs'], greaterThanOrEqualTo(1000));
    // The app lets go of it: that is when it ended.
    await read.cancel();
    expect(runtime.onTheWay, isEmpty);
    expect(calls().single['durationMs'], greaterThanOrEqualTo(1000));
    expect(calls().single.containsKey('pending'), isFalse);
  });

  test('a report keeps what it had when a call goes on after it', () async {
    final body = http.get(at('/slow-body'));
    while (calls().isEmpty) {
      await wait(5);
    }
    final frozen = runtime.freezeEvents();
    final before = calls(frozen.toJson()).single;
    await body;
    expect(calls(frozen.toJson()).single, before);
    expect(calls().single['durationMs'], isNot(before['durationMs']));
  });

  test('a body that nobody reads ended with its headers', () async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    await (await client.getUrl(at('/slow-body'))).close();
    expect(runtime.onTheWay, isEmpty);
    expect(calls().single['statusCode'], 200);
  });

  test('a channel the app keeps open keeps nobody waiting', () async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final response = await (await client.getUrl(at('/stream'))).close();
    final events = StreamIterator(response.transform(utf8.decoder));
    expect(await events.moveNext(), isTrue);
    expect(events.current, 'data: 1\n\n');
    expect(runtime.onTheWay, isEmpty);
    await events.cancel();
  });

  test('an image on its way counts, and is no event once it loads', () async {
    final body = http.get(at('/slow.png'));
    await wait(100);
    expect(runtime.onTheWay, hasLength(1));
    await body;
    expect(runtime.onTheWay, isEmpty);
    expect(calls(), isEmpty);
  });

  test('a request the app gives up on is not on its way', () async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final request = await client.getUrl(at('/data'));
    expect(runtime.onTheWay, hasLength(1));
    request.abort();
    expect(runtime.onTheWay, isEmpty);
    await expectLater(request.done, throwsA(anything));
  });

  test('requests that are never sent do not pile up', () async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    await Future.wait([for (var i = 0; i < 70; i++) client.getUrl(at('/$i'))]);
    expect(runtime.onTheWay, hasLength(60));
  });

  test('the call of the person before is not the next one\'s', () async {
    final failed = expectLater(http.get(at('/never')), throwsA(anything));
    final body = http.get(at('/slow-body'));
    while (calls().isEmpty) {
      await wait(5);
    }
    Nabrila.clearSession();
    await body;
    await wait(1000);
    expect(reported(), isEmpty);
    await server.close(force: true);
    await failed;
    expect(reported(), isEmpty);
  });

  test('the app reads the answer as if nobody were there', () async {
    final client = HttpClient();
    addTearDown(() => client.close(force: true));
    final response = await (await client.getUrl(at('/data'))).close();
    expect(response.statusCode, 200);
    expect(response.reasonPhrase, 'OK');
    expect(response.headers.contentType?.mimeType, 'application/json');
    expect(response.isRedirect, isFalse);
    expect(response.redirects, isEmpty);
    expect(response.cookies, isEmpty);
    expect(response.persistentConnection, isTrue);
    expect(response.connectionInfo?.remotePort, server.port);
    expect(response.certificate, isNull);
    expect(
      response.compressionState,
      HttpClientResponseCompressionState.notCompressed,
    );
    expect(await utf8.decodeStream(response), '{"ok":true}');
    // As any other: a body is read once.
    expect(() => response.listen((_) {}), throwsStateError);
  });
}
