import 'dart:async';
import 'dart:io';

import 'network_hook.dart';
import 'watched_call.dart';

/// The answer to a [WatchedCall]: the app reads its body as it comes, and
/// everything else goes to [inner] as it is.
class RecordingResponse extends StreamView<List<int>>
    implements HttpClientResponse {
  RecordingResponse(this.inner, WatchedCall call) : super(call.follow(inner));

  final HttpClientResponse inner;

  @override
  X509Certificate? get certificate => inner.certificate;

  @override
  HttpClientResponseCompressionState get compressionState =>
      inner.compressionState;

  @override
  HttpConnectionInfo? get connectionInfo => inner.connectionInfo;

  @override
  int get contentLength => inner.contentLength;

  @override
  List<Cookie> get cookies => inner.cookies;

  @override
  Future<Socket> detachSocket() => inner.detachSocket();

  @override
  HttpHeaders get headers => inner.headers;

  @override
  bool get isRedirect => inner.isRedirect;

  @override
  bool get persistentConnection => inner.persistentConnection;

  @override
  String get reasonPhrase => inner.reasonPhrase;

  @override
  Future<HttpClientResponse> redirect([
    String? method,
    Uri? url,
    bool? followLoops,
  ]) => inner.redirect(method, url, followLoops);

  @override
  List<RedirectInfo> get redirects => inner.redirects;

  @override
  int get statusCode => inner.statusCode;

  // See `RecordingHttpClient.noSuchMethod`.
  @override
  dynamic noSuchMethod(Invocation invocation) {
    NabrilaHttpOverrides.stepOut('HttpClientResponse.${invocation.memberName}');
    return super.noSuchMethod(invocation);
  }
}
