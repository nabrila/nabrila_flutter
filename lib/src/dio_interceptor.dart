import 'dart:convert';

import 'package:dio/dio.dart';

import 'events.dart' show clip;
import 'guard.dart';
import 'network_claims.dart';
import 'redaction.dart';
import 'runtime.dart';

const String _watchKey = 'nabrila_stopwatch';
const String _sessionKey = 'nabrila_session';
const String _claimKey = 'nabrila_claim';

/// Records each Dio call into the ring buffer.
///
/// Not needed to see the calls: the SDK records every `dart:io` call on its
/// own, Dio's included. Use it for [captureBodies], or for an adapter that
/// does not go through `dart:io`. A call it records is not recorded again
/// by the automatic hook.
///
/// By default it keeps only method, sanitized URL, status, duration and sizes.
/// With [captureBodies] it also keeps headers and body previews, after
/// redacting `authorization`, `cookie`, `token`, `password`, `secret` and
/// `api_key` values. Bytes, files and non-text bodies are left out. While
/// the SDK is disabled it does nothing.
class NabrilaDioInterceptor extends Interceptor {
  NabrilaDioInterceptor({this.captureBodies = false});

  final bool captureBodies;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    SdkGuard.run('dio.onRequest', () {
      options.extra[_watchKey] = Stopwatch()..start();
      options.extra[_sessionKey] = NabrilaRuntime.current?.session;
      options.extra[_claimKey] = claimCall(options.method, options.uri);
    });
    handler.next(options);
  }

  @override
  void onResponse(
    Response<dynamic> response,
    ResponseInterceptorHandler handler,
  ) {
    SdkGuard.run(
      'dio.onResponse',
      () => _record(response.requestOptions, response),
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    SdkGuard.run(
      'dio.onError',
      () => _record(err.requestOptions, err.response),
    );
    handler.next(err);
  }

  void _record(RequestOptions options, Response<dynamic>? response) {
    final claim = options.extra.remove(_claimKey);
    if (claim is CallClaim) releaseCall(claim);
    final runtime = NabrilaRuntime.current;
    final watch = options.extra[_watchKey];
    if (runtime == null || watch is! Stopwatch) return;
    final length = int.tryParse(
      response?.headers.value(Headers.contentLengthHeader) ?? '',
    );
    runtime.recordHttp(
      method: options.method,
      url: options.uri,
      statusCode: response?.statusCode,
      duration: watch.elapsed,
      reqBytes: int.tryParse(
        options.headers[Headers.contentLengthHeader]?.toString() ?? '',
      ),
      resBytes: length,
      captureBodies: captureBodies,
      startedIn: options.extra[_sessionKey] as int?,
      call: claim is CallClaim ? claim.call : null,
      reqHeaders: options.headers.map((k, v) => MapEntry(k, ['$v'])),
      resHeaders: response?.headers.map,
      reqBody: captureBodies ? _text(options.data, options.contentType) : null,
      resBody: captureBodies
          ? _text(
              response?.data,
              response?.headers.value(Headers.contentTypeHeader),
            )
          : null,
    );
  }

  /// A text preview of [data], or null for bytes, files, streams and any
  /// body whose [contentType] is not text: a photo is never serialized,
  /// and its first bytes (EXIF, location) never reach the report.
  String? _text(Object? data, String? contentType) {
    if (data == null) return null;
    if (contentType != null && !isTextContentType(contentType)) return null;
    if (data is String) return data;
    if (data is! Map && data is! List) return null;
    if (data is List<int>) return null;
    try {
      return _encodeHead(data, maxParsedBody);
    } on Object {
      return null;
    }
  }
}

/// `jsonEncode(data)`, stopping once there is more than the [limit] that
/// [sanitizeBody] reads: a list of megabytes is not written out to be cut.
String _encodeHead(Object? data, int limit) {
  final out = StringBuffer();
  final parents = Set<Object>.identity();
  void write(Object? value) {
    if (value is String) {
      final cut = value.length > limit ? clip(value, limit) : value;
      out.write(jsonEncode(cut));
    } else if (value == null || value is num || value is bool) {
      out.write(jsonEncode(value));
    } else if (value is! List && value is! Map) {
      write((value as dynamic).toJson());
    } else {
      if (!parents.add(value)) throw JsonCyclicError(value);
      if (value is List) {
        out.write('[');
        for (var i = 0; i < value.length && out.length <= limit; i++) {
          if (i > 0) out.write(',');
          write(value[i]);
        }
        out.write(']');
      } else {
        out.write('{');
        var comma = '';
        for (final entry in (value as Map).entries) {
          if (out.length > limit) break;
          out.write('$comma${jsonEncode(entry.key as String)}:');
          comma = ',';
          write(entry.value);
        }
        out.write('}');
      }
      parents.remove(value);
    }
  }

  write(data);
  return out.toString();
}
