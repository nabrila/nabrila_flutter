import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import 'guard.dart';
import 'network_claims.dart';
import 'redaction.dart';
import 'runtime.dart';
import 'watched_call.dart';

/// Most bytes of a body read for its preview; the rest still streams to
/// the app, untouched.
const int _maxPreviewBytes = 64 * 1024;

/// Wraps a `package:http` client and records each call into the ring buffer.
///
/// Not needed to see the calls: the SDK records every `dart:io` call on its
/// own. Use it for [captureBodies], or for a client that does not go
/// through `dart:io` (`cronet_http`, `cupertino_http`). A call it records
/// is not recorded again by the automatic hook.
///
/// By default it keeps only method, sanitized URL, status, duration and sizes.
/// With [captureBodies] it also keeps headers and a preview of text bodies
/// (JSON, forms, XML, plain text), after redacting `authorization`,
/// `cookie`, `token`, `password`, `secret` and `api_key` values. Binary
/// bodies (images, files) are never read as text, and the response still
/// streams to the app as it arrives. While the SDK is disabled it just
/// forwards the call.
class NabrilaHttpClient extends http.BaseClient {
  NabrilaHttpClient(this._inner, {this.captureBodies = false});

  final http.Client _inner;
  final bool captureBodies;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final runtime = NabrilaRuntime.current;
    if (runtime == null) return _inner.send(request);

    // What the SDK prepares runs in the guard; the app's request and its
    // answer (or its error) pass through untouched.
    final start = SdkGuard.run('http.start', () {
      final reqBody = captureBodies ? _requestPreview(request) : null;
      final reqHeaders = {
        for (final e in request.headers.entries) e.key: [e.value],
      };
      final call = WatchedCall.start(request.method, request.url);
      return (Stopwatch()..start(), runtime.session, reqBody, reqHeaders, call);
    });
    if (start == null) return _inner.send(request);
    final (watch, session, reqBody, reqHeaders, call) = start;

    final http.StreamedResponse response;
    try {
      // Marked so the automatic hook on `HttpClient` leaves it to this
      // wrapper: the call is recorded once, with what this wrapper keeps.
      response = await runZoned(
        () => _inner.send(request),
        zoneValues: {recordedByWrapper: call ?? true},
      );
    } catch (_) {
      SdkGuard.run(
        'http.error',
        () => runtime.recordHttp(
          method: request.method,
          url: request.url,
          statusCode: null,
          duration: watch.elapsed,
          reqBytes: request.contentLength,
          captureBodies: captureBodies,
          reqHeaders: reqHeaders,
          reqBody: reqBody,
          startedIn: session,
          call: call,
        ),
      );
      rethrow;
    }

    final event = SdkGuard.run(
      'http.response',
      () => runtime.recordHttp(
        method: request.method,
        url: request.url,
        statusCode: response.statusCode,
        duration: watch.elapsed,
        reqBytes: request.contentLength,
        resBytes: response.contentLength,
        captureBodies: captureBodies,
        reqHeaders: reqHeaders,
        resHeaders: {
          for (final e in response.headers.entries) e.key: [e.value],
        },
        reqBody: reqBody,
        startedIn: session,
        call: call,
      ),
    );
    if (!captureBodies ||
        event == null ||
        !isTextContentType(response.headers['content-type'])) {
      return response;
    }
    return SdkGuard.run(
          'http.body',
          () => _teed(response, (preview, total) {
            SdkGuard.run('http.body', () {
              if (runtime.session != session) return;
              runtime.completeHttp(
                event,
                resBody: utf8.decode(preview, allowMalformed: true),
                resBytes: total,
              );
            });
          }),
        ) ??
        response;
  }

  @override
  void close() => _inner.close();
}

/// The start of a text request body, or null for a binary or unknown one.
/// The request itself is never changed.
String? _requestPreview(http.BaseRequest request) {
  if (request is! http.Request) return null;
  if (!isTextContentType(request.headers['content-type'])) return null;
  final bytes = request.bodyBytes;
  return utf8.decode(
    bytes.length > _maxPreviewBytes
        ? bytes.sublist(0, _maxPreviewBytes)
        : bytes,
    allowMalformed: true,
  );
}

/// [response] with a stream that hands every chunk on as it arrives and
/// copies the first [_maxPreviewBytes] aside; [done] gets them when the
/// body ends.
http.StreamedResponse _teed(
  http.StreamedResponse response,
  void Function(Uint8List preview, int total) done,
) {
  final preview = BytesBuilder();
  var total = 0;
  final stream = response.stream.transform(
    StreamTransformer<List<int>, List<int>>.fromHandlers(
      handleData: (chunk, sink) {
        SdkGuard.run('http.chunk', () {
          total += chunk.length;
          final room = _maxPreviewBytes - preview.length;
          if (room > 0) {
            preview.add(chunk.length <= room ? chunk : chunk.sublist(0, room));
          }
        });
        sink.add(chunk);
      },
      handleDone: (sink) {
        SdkGuard.run('http.done', () => done(preview.takeBytes(), total));
        sink.close();
      },
    ),
  );
  if (response case http.BaseResponseWithUrl(:final url)) {
    if (response is IOStreamedResponse) {
      return _IoPreview(response, stream, url);
    }
    return _PreviewWithUrl(response, stream, url);
  }
  if (response is IOStreamedResponse) return _IoPreviewBase(response, stream);
  return http.StreamedResponse(
    stream,
    response.statusCode,
    contentLength: response.contentLength,
    request: response.request,
    headers: response.headers,
    isRedirect: response.isRedirect,
    persistentConnection: response.persistentConnection,
    reasonPhrase: response.reasonPhrase,
  );
}

class _IoPreviewBase extends IOStreamedResponse {
  _IoPreviewBase(this.original, Stream<List<int>> stream)
    : super(
        stream,
        original.statusCode,
        contentLength: original.contentLength,
        request: original.request,
        headers: original.headers,
        isRedirect: original.isRedirect,
        persistentConnection: original.persistentConnection,
        reasonPhrase: original.reasonPhrase,
      );
  final IOStreamedResponse original;
  @override
  Future<Socket> detachSocket() => original.detachSocket();
}

class _IoPreview extends _IoPreviewBase implements http.BaseResponseWithUrl {
  _IoPreview(super.original, super.stream, this.url);
  @override
  final Uri url;
}

class _PreviewWithUrl extends http.StreamedResponse
    implements http.BaseResponseWithUrl {
  _PreviewWithUrl(
    http.StreamedResponse original,
    Stream<List<int>> stream,
    this.url,
  ) : super(
        stream,
        original.statusCode,
        contentLength: original.contentLength,
        request: original.request,
        headers: original.headers,
        isRedirect: original.isRedirect,
        persistentConnection: original.persistentConnection,
        reasonPhrase: original.reasonPhrase,
      );
  @override
  final Uri url;
}
