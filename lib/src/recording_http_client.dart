import 'dart:async';
import 'dart:io';

import 'guard.dart';
import 'network_hook.dart';
import 'network_claims.dart';
import 'recording_request.dart';
import 'watched_call.dart';

/// An `HttpClient` that records each call and hands everything else to
/// [inner] as it is.
class RecordingHttpClient implements HttpClient {
  RecordingHttpClient(this.inner);

  final HttpClient inner;

  Future<HttpClientRequest> _watch(
    String method,
    Uri url,
    Future<HttpClientRequest> opened,
  ) {
    final start = SdkGuard.run('network.open', () {
      final wrapper = Zone.current[recordedByWrapper];
      if (wrapper != null) {
        return wrapper is WatchedCall ? (wrapper, false) : null;
      }
      final claim = takeClaim(method, url);
      final call = WatchedCall.start(method, url);
      claim?.call = call;
      return call == null ? null : (call, claim == null);
    });
    if (start == null) return opened;
    final (call, records) = start;
    return opened.then(
      (request) =>
          SdkGuard.run(
            'network.request',
            () => RecordingRequest(request, call, records: records),
          ) ??
          request,
      onError: (Object error, StackTrace stack) {
        // No connection (offline, refused, DNS): the call still happened.
        SdkGuard.run(
          'network.error',
          () => answerCall(call, null, records: records),
        );
        return Future<HttpClientRequest>.error(error, stack);
      },
    );
  }

  static Uri _url(String host, int port, String path) =>
      Uri(scheme: 'http', host: host, port: port).resolve(path);

  @override
  Future<HttpClientRequest> openUrl(String method, Uri url) =>
      _watch(method, url, inner.openUrl(method, url));

  @override
  Future<HttpClientRequest> open(
    String method,
    String host,
    int port,
    String path,
  ) => _watch(
    method,
    _url(host, port, path),
    inner.open(method, host, port, path),
  );

  @override
  Future<HttpClientRequest> get(String host, int port, String path) =>
      _watch('GET', _url(host, port, path), inner.get(host, port, path));

  @override
  Future<HttpClientRequest> getUrl(Uri url) =>
      _watch('GET', url, inner.getUrl(url));

  @override
  Future<HttpClientRequest> post(String host, int port, String path) =>
      _watch('POST', _url(host, port, path), inner.post(host, port, path));

  @override
  Future<HttpClientRequest> postUrl(Uri url) =>
      _watch('POST', url, inner.postUrl(url));

  @override
  Future<HttpClientRequest> put(String host, int port, String path) =>
      _watch('PUT', _url(host, port, path), inner.put(host, port, path));

  @override
  Future<HttpClientRequest> putUrl(Uri url) =>
      _watch('PUT', url, inner.putUrl(url));

  @override
  Future<HttpClientRequest> delete(String host, int port, String path) =>
      _watch('DELETE', _url(host, port, path), inner.delete(host, port, path));

  @override
  Future<HttpClientRequest> deleteUrl(Uri url) =>
      _watch('DELETE', url, inner.deleteUrl(url));

  @override
  Future<HttpClientRequest> patch(String host, int port, String path) =>
      _watch('PATCH', _url(host, port, path), inner.patch(host, port, path));

  @override
  Future<HttpClientRequest> patchUrl(Uri url) =>
      _watch('PATCH', url, inner.patchUrl(url));

  @override
  Future<HttpClientRequest> head(String host, int port, String path) =>
      _watch('HEAD', _url(host, port, path), inner.head(host, port, path));

  @override
  Future<HttpClientRequest> headUrl(Uri url) =>
      _watch('HEAD', url, inner.headUrl(url));

  @override
  Duration get idleTimeout => inner.idleTimeout;
  @override
  set idleTimeout(Duration value) => inner.idleTimeout = value;

  @override
  Duration? get connectionTimeout => inner.connectionTimeout;
  @override
  set connectionTimeout(Duration? value) => inner.connectionTimeout = value;

  @override
  int? get maxConnectionsPerHost => inner.maxConnectionsPerHost;
  @override
  set maxConnectionsPerHost(int? value) => inner.maxConnectionsPerHost = value;

  @override
  bool get autoUncompress => inner.autoUncompress;
  @override
  set autoUncompress(bool value) => inner.autoUncompress = value;

  @override
  String? get userAgent => inner.userAgent;
  @override
  set userAgent(String? value) => inner.userAgent = value;

  @override
  set authenticate(
    Future<bool> Function(Uri url, String scheme, String? realm)? f,
  ) => inner.authenticate = f;

  @override
  void addCredentials(
    Uri url,
    String realm,
    HttpClientCredentials credentials,
  ) => inner.addCredentials(url, realm, credentials);

  @override
  set connectionFactory(
    Future<ConnectionTask<Socket>> Function(
      Uri url,
      String? proxyHost,
      int? proxyPort,
    )?
    f,
  ) => inner.connectionFactory = f;

  @override
  set findProxy(String Function(Uri url)? f) => inner.findProxy = f;

  @override
  set authenticateProxy(
    Future<bool> Function(String host, int port, String scheme, String? realm)?
    f,
  ) => inner.authenticateProxy = f;

  @override
  void addProxyCredentials(
    String host,
    int port,
    String realm,
    HttpClientCredentials credentials,
  ) => inner.addProxyCredentials(host, port, realm, credentials);

  @override
  set badCertificateCallback(
    bool Function(X509Certificate cert, String host, int port)? callback,
  ) => inner.badCertificateCallback = callback;

  @override
  set keyLog(Function(String line)? callback) => inner.keyLog = callback;

  @override
  void close({bool force = false}) => inner.close(force: force);

  // A member a newer `dart:io` adds to `HttpClient` still compiles here (the
  // app keeps building with the next Flutter), but this wrapper cannot hand
  // it on: the hook steps out, so only this one call fails, and
  // `test/http_client_members_test.dart` fails in CI before that.
  @override
  dynamic noSuchMethod(Invocation invocation) {
    NabrilaHttpOverrides.stepOut('HttpClient.${invocation.memberName}');
    return super.noSuchMethod(invocation);
  }
}
