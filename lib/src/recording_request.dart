import 'dart:convert';
import 'dart:io';

import 'guard.dart';
import 'network_hook.dart';
import 'recording_response.dart';
import 'runtime.dart';
import 'watched_call.dart';

/// A request that follows its [WatchedCall] until the answer (or the error)
/// comes back from [close] and its body is read; everything else goes to
/// [inner] as it is. It [_records] the call unless a wrapper of the app does.
class RecordingRequest implements HttpClientRequest {
  RecordingRequest(this.inner, this._call, {required this._records});

  final HttpClientRequest inner;
  final WatchedCall _call;
  final bool _records;
  Future<HttpClientResponse>? _closing;

  @override
  Future<HttpClientResponse> close() {
    return _closing ??= inner.close().then(
      (response) =>
          SdkGuard.run('network.response', () {
            _answered(response);
            return WatchedCall.neverEnds(response)
                ? response
                : RecordingResponse(response, _call);
          }) ??
          response,
      onError: (Object error, StackTrace stack) {
        SdkGuard.run('network.error', () => _answered(null));
        // The app gets its error as it would without the SDK.
        return Future<HttpClientResponse>.error(error, stack);
      },
    );
  }

  void _answered(HttpClientResponse? response) => answerCall(
    _call,
    response,
    records: _records,
    reqBytes: inner.contentLength < 0 ? null : inner.contentLength,
  );

  @override
  Future<HttpClientResponse> get done => inner.done;

  @override
  void abort([Object? exception, StackTrace? stackTrace]) {
    // Once it is closed, [close] fails and tells.
    if (_closing == null) SdkGuard.run('network.abort', _call.dropped);
    inner.abort(exception, stackTrace);
  }

  @override
  bool get bufferOutput => inner.bufferOutput;
  @override
  set bufferOutput(bool value) => inner.bufferOutput = value;

  @override
  int get contentLength => inner.contentLength;
  @override
  set contentLength(int value) => inner.contentLength = value;

  @override
  bool get followRedirects => inner.followRedirects;
  @override
  set followRedirects(bool value) => inner.followRedirects = value;

  @override
  int get maxRedirects => inner.maxRedirects;
  @override
  set maxRedirects(int value) => inner.maxRedirects = value;

  @override
  bool get persistentConnection => inner.persistentConnection;
  @override
  set persistentConnection(bool value) => inner.persistentConnection = value;

  @override
  Encoding get encoding => inner.encoding;
  @override
  set encoding(Encoding value) => inner.encoding = value;

  @override
  HttpConnectionInfo? get connectionInfo => inner.connectionInfo;

  @override
  List<Cookie> get cookies => inner.cookies;

  @override
  HttpHeaders get headers => inner.headers;

  @override
  String get method => inner.method;

  @override
  Uri get uri => inner.uri;

  @override
  void add(List<int> data) => inner.add(data);

  @override
  void addError(Object error, [StackTrace? stackTrace]) =>
      inner.addError(error, stackTrace);

  @override
  Future<void> addStream(Stream<List<int>> stream) => inner.addStream(stream);

  @override
  Future<void> flush() => inner.flush();

  @override
  void write(Object? object) => inner.write(object);

  @override
  void writeAll(Iterable<Object?> objects, [String separator = '']) =>
      inner.writeAll(objects, separator);

  @override
  void writeCharCode(int charCode) => inner.writeCharCode(charCode);

  @override
  void writeln([Object? object = '']) => inner.writeln(object);

  // See [RecordingHttpClient.noSuchMethod].
  @override
  dynamic noSuchMethod(Invocation invocation) {
    NabrilaHttpOverrides.stepOut('HttpClientRequest.${invocation.memberName}');
    return super.noSuchMethod(invocation);
  }
}

/// The answer to [call] arrived, or null when it failed. When the automatic
/// hook [records] it, it keeps method, sanitized URL, status, time and sizes,
/// never headers or bodies.
void answerCall(
  WatchedCall call,
  HttpClientResponse? response, {
  required bool records,
  int? reqBytes,
}) {
  final runtime = NabrilaRuntime.current;
  // Images that load fine (`Image.network` and its caches) would push the
  // app's calls out of the last 150 events; a broken one is kept.
  final isImage =
      response != null &&
      response.statusCode < 400 &&
      response.headers.contentType?.primaryType == 'image';
  if (runtime == null || !records || isImage) return call.answered(call.event);
  runtime.recordHttp(
    method: call.method,
    url: call.url,
    statusCode: response?.statusCode,
    duration: call.watch.elapsed,
    reqBytes: reqBytes,
    resBytes: response == null || response.contentLength < 0
        ? null
        : response.contentLength,
    call: call,
  );
}
