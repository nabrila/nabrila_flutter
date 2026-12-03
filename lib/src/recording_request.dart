import 'dart:convert';
import 'dart:io';

import 'guard.dart';
import 'network_hook.dart';
import 'runtime.dart';

/// A request that records its call when the answer (or the error) comes
/// back from [close]; everything else goes to [inner] as it is.
class RecordingRequest implements HttpClientRequest {
  RecordingRequest(
    this.inner,
    this._method,
    this._url,
    this._watch,
    this._session,
  );

  final HttpClientRequest inner;

  /// As the app opened it.
  final String _method;
  final Uri _url;
  final Stopwatch _watch;
  final int _session;

  @override
  Future<HttpClientResponse> close() => inner.close().then(
    (response) {
      SdkGuard.run('network.response', () => _record(response));
      return response;
    },
    onError: (Object error, StackTrace stack) {
      SdkGuard.run('network.error', () => _record(null));
      // The app gets its error as it would without the SDK.
      return Future<HttpClientResponse>.error(error, stack);
    },
  );

  void _record(HttpClientResponse? response) => recordCall(
    _method,
    _url,
    _watch,
    _session,
    response,
    inner.contentLength < 0 ? null : inner.contentLength,
  );

  @override
  Future<HttpClientResponse> get done => inner.done;

  @override
  void abort([Object? exception, StackTrace? stackTrace]) =>
      inner.abort(exception, stackTrace);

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

/// Records one call of the automatic hook: method, sanitized URL, status,
/// time and sizes, never headers or bodies.
void recordCall(
  String method,
  Uri url,
  Stopwatch watch,
  int session,
  HttpClientResponse? response,
  int? reqBytes,
) {
  final runtime = NabrilaRuntime.current;
  if (runtime == null) return;
  if (url.toString().startsWith(runtime.endpoint)) return;
  // Images that load fine (`Image.network` and its caches) would push the
  // app's calls out of the last 150 events; a broken one is kept.
  if (response != null &&
      response.statusCode < 400 &&
      response.headers.contentType?.primaryType == 'image') {
    return;
  }
  runtime.recordHttp(
    method: method,
    url: url,
    statusCode: response?.statusCode,
    duration: watch.elapsed,
    reqBytes: reqBytes,
    resBytes: response == null || response.contentLength < 0
        ? null
        : response.contentLength,
    startedIn: session,
  );
}
