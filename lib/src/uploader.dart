import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'envelope.dart';
import 'manifest.dart' show sdkVersion;
import 'report_types.dart';

export 'report_types.dart' show UploadFailure, UploadResult;

class UploadException implements Exception {
  UploadException(
    this.failure, [
    this.statusCode,
    this.retryAfter,
    this.permanent = false,
  ]);

  final UploadFailure failure;
  final int? statusCode;

  /// How long the server asked to wait (`Retry-After`), if it said.
  final Duration? retryAfter;

  /// True only when the Nabrila API itself refused the report (a JSON
  /// `{"error": …}` with a code that never changes on a retry). A bare 401,
  /// 403 or 400 from a hotel login page, a proxy or a firewall is not
  /// permanent: the report waits until it reaches the real server.
  final bool permanent;

  /// Whether the same bytes may succeed later.
  bool get retryable => !permanent;

  /// The API refused it for the team's plan: the month's reports are used
  /// up (`quota`) or the app is paused (`plan_limit`, after a downgrade or
  /// in a frozen workspace). The report waits on the phone for the month to
  /// reset or the team to change its plan; no quick retry helps.
  bool get waitsForPlan =>
      !permanent &&
      (failure == UploadFailure.quota || failure == UploadFailure.planLimit);

  @override
  String toString() => 'UploadException($failure, $statusCode)';
}

/// Header that proves a key upload belongs to the report it names.
const String keyTokenHeader = 'X-Nabrila-Key-Token';

/// Marks an upload from the outbox, and the question before it: the server
/// counts them apart, so a team whose saved reports all go at once does not
/// use up the minute of whoever sends a new one.
const Map<String, String> _savedHeader = {'X-Nabrila-Saved': '1'};

/// Longest silence allowed while sending or receiving: a link that stops
/// moving is cut then, however long the whole upload may take.
const Duration idleTimeout = Duration(seconds: 30);

/// Largest response body kept from the API (matches native uploaders' 64 KB cap).
const int _maxReplyBytes = 64 * 1024;

/// `POST {endpoint}/api/v1/reports`, then `PUT .../{id}/key` if the server
/// asks for custody and does not have the key yet (architecture.md,
/// sections 3.3 and 3.6). The server answers a repeat of the same envelope
/// with the report it already made (200 instead of 201), so sending again
/// after a cut never makes a second report.
///
/// With [keepKeyOnDevice] the key is never sent, whatever the server says.
/// The key also stays when the server asks for it without a `keyToken`.
/// [saved] says that the report waited in the outbox ([_savedHeader]).
/// [onTook] hears each piece of the report the open connection takes.
Future<UploadResult> uploadReport({
  required http.Client client,
  required String endpoint,
  required String appKey,
  required SealedReport sealed,
  bool keepKeyOnDevice = false,
  bool saved = false,
  Duration idle = idleTimeout,
  DateTime Function()? clock,
  void Function({required bool last})? onTook,
}) async {
  final response = await _send(
    client,
    'POST',
    Uri.parse('$endpoint/api/v1/reports'),
    appKey,
    sealed.envelope,
    idle: idle,
    headers: saved ? _savedHeader : const {},
    onTook: onTook,
  );
  if (response.statusCode != 201 && response.statusCode != 200) {
    throw _failure(response, (clock ?? DateTime.now)());
  }

  // A 2xx that is not our JSON (a captive portal's login page, a proxy)
  // means the report never reached Nabrila: it is retried.
  final Map<String, Object?> json;
  try {
    json = (jsonDecode(utf8.decode(response.bodyBytes)) as Map)
        .cast<String, Object?>();
  } on Object {
    throw UploadException(UploadFailure.server, response.statusCode);
  }
  final id = json['id'];
  if (id is! String || id.isEmpty) {
    throw UploadException(UploadFailure.server, response.statusCode);
  }
  final expiresAt = json['expiresAt'];
  final serverKeeps = json['keyCustody'] == 'server' && !keepKeyOnDevice;
  final token = json['keyToken'];
  final keyToken = token is String && token.isNotEmpty ? token : null;
  var stored = false;
  var failed = false;
  var refused = false;
  if (serverKeeps && json['keyStored'] == true) {
    stored = true;
  } else if (serverKeeps && keyToken == null) {
    debugPrint(
      'nabrila: the server asked for the key of $id without a keyToken; '
      'the key stays on the phone.',
    );
    failed = true;
  } else if (serverKeeps) {
    final outcome = await storeKey(
      client: client,
      endpoint: endpoint,
      appKey: appKey,
      id: id,
      key: sealed.key,
      keyToken: keyToken!,
    );
    stored = outcome == KeyUpload.stored;
    failed = !stored;
    // A refusal is final: the token is dropped so nobody retries it.
    if (outcome == KeyUpload.refused) refused = true;
  }
  return UploadResult(
    id: id,
    link: buildShareLink(id: id, key: sealed.key, origin: endpoint),
    expiresAt: expiresAt is String ? expiresAt : null,
    held: json['held'] == true,
    keyStoredOnServer: stored,
    keyCustodyFailed: failed,
    keyToken: failed && !refused ? keyToken : null,
  );
}

/// Asks whether the server takes a report of this app now, before sending a
/// whole one: an upload of one byte, which the API refuses as a broken
/// envelope once the burst limit and the key let it in, and keeps nothing.
/// Throws what would only delay a report; a final refusal is left for the
/// report itself.
Future<void> askForRoom({
  required http.Client client,
  required String endpoint,
  required String appKey,
  DateTime Function()? clock,
}) async {
  final response = await _send(
    client,
    'POST',
    Uri.parse('$endpoint/api/v1/reports'),
    appKey,
    Uint8List(1),
    headers: _savedHeader,
  );
  final refusal = _failure(response, (clock ?? DateTime.now)());
  if (refusal.retryable) throw refusal;
}

/// What became of a key upload.
enum KeyUpload {
  /// `204`: the server keeps the key.
  stored,

  /// `403`, `404` or `400`: the server will never take it (wrong token, the
  /// report is gone or can no longer take a key, a malformed key). Final.
  refused,

  /// A network failure, a `503` or anything else: tried again later.
  failed,
}

/// `PUT .../{id}/key`: gives the key to the plans that keep it, with the
/// [keyToken] the upload got. Also used later on its own when the first
/// try failed.
Future<KeyUpload> storeKey({
  required http.Client client,
  required String endpoint,
  required String appKey,
  required String id,
  required Uint8List key,
  required String keyToken,
}) async {
  try {
    final response = await _send(
      client,
      'PUT',
      Uri.parse('$endpoint/api/v1/reports/${Uri.encodeComponent(id)}/key'),
      appKey,
      key,
      headers: {keyTokenHeader: keyToken},
    );
    return switch (response.statusCode) {
      204 => KeyUpload.stored,
      403 || 404 || 400 => KeyUpload.refused,
      _ => KeyUpload.failed,
    };
  } on UploadException {
    return KeyUpload.failed;
  }
}

/// Which SDK and platform is calling, so Nabrila can count live installs per
/// version (D31). Nothing about the device or the person.
@visibleForTesting
String get clientHeader {
  final platform = switch (defaultTargetPlatform) {
    TargetPlatform.android => 'android',
    TargetPlatform.iOS => 'ios',
    _ => 'other',
  };
  return 'nabrila-flutter/$sdkVersion ($platform)';
}

/// One request that is really cancelled when it runs out of time: a plain
/// `.timeout` would leave the old upload running and the retry would share
/// the weak link with it. It is cut after [idle] without a byte going out
/// or coming in. A slow upload can keep moving for up to 15 minutes (CL-06).
Future<http.Response> _send(
  http.Client client,
  String method,
  Uri url,
  String appKey,
  List<int> body, {
  Duration idle = idleTimeout,
  Map<String, String> headers = const {},
  String contentType = 'application/octet-stream',
  void Function({required bool last})? onTook,
}) async {
  final abort = Completer<void>();
  void cut() {
    if (!abort.isCompleted) abort.complete();
  }

  final total = Timer(const Duration(minutes: 15), cut);
  var quiet = Timer(idle, cut);
  var finished = false;
  void moved() {
    // The body stream may still hand out a last chunk after the request
    // ended; it must not start a timer nobody will cancel.
    if (finished) return;
    quiet.cancel();
    quiet = Timer(idle, cut);
  }

  final request =
      http.AbortableStreamedRequest(method, url, abortTrigger: abort.future)
        ..followRedirects = false
        ..headers['Content-Type'] = contentType
        ..headers['X-Nabrila-Client'] = clientHeader
        ..headers.addAll(headers)
        ..contentLength = body.length;
  request.headers['Authorization'] = 'Bearer $appKey';
  final aborted = abort.future.then<Never>(
    (_) => throw TimeoutException('nabrila upload'),
  );
  // Never reported as unhandled when the request ends first.
  aborted.ignore();
  try {
    unawaited(
      request.sink
          .addStream(
            _chunks(body, moved, (last) {
              if (!finished) onTook?.call(last: last);
            }),
          )
          .whenComplete(request.sink.close)
          .catchError((Object _) {}),
    );
    final streamed = await Future.any([client.send(request), aborted]);
    final bytes = BytesBuilder(copy: false);
    final readingDone = Completer<void>();
    late final StreamSubscription<List<int>> sub;
    sub = streamed.stream.listen(
      (chunk) {
        moved();
        final room = _maxReplyBytes - bytes.length;
        if (room > 0) {
          bytes.add(chunk.length <= room ? chunk : chunk.sublist(0, room));
        }
        if (bytes.length >= _maxReplyBytes) {
          unawaited(sub.cancel());
          if (!readingDone.isCompleted) readingDone.complete();
        }
      },
      onError: (Object error, StackTrace stack) {
        if (!readingDone.isCompleted) readingDone.completeError(error, stack);
      },
      onDone: () {
        if (!readingDone.isCompleted) readingDone.complete();
      },
      cancelOnError: true,
    );
    try {
      await Future.any([readingDone.future, aborted]);
    } finally {
      unawaited(sub.cancel());
    }
    return http.Response.bytes(
      bytes.takeBytes(),
      streamed.statusCode,
      headers: streamed.headers,
      request: streamed.request,
      reasonPhrase: streamed.reasonPhrase,
    );
  } on Object {
    throw UploadException(UploadFailure.network);
  } finally {
    finished = true;
    total.cancel();
    quiet.cancel();
    cut();
  }
}

/// [body] in 16 KB pieces, handed out as the connection takes them; each
/// one counts as progress. [took] is told after each one was taken, which
/// waits for the connection to be open.
Stream<List<int>> _chunks(
  List<int> body,
  void Function() moved,
  void Function(bool last) took,
) async* {
  const size = 16 * 1024;
  for (var start = 0; start < body.length; start += size) {
    moved();
    yield body.sublist(start, math.min(start + size, body.length));
    took(start + size >= body.length);
  }
  moved();
}

/// Codes of the Nabrila API that a retry never changes.
const Map<String, UploadFailure> _permanent = {
  'invalid_key': UploadFailure.invalidKey,
  'suspended': UploadFailure.suspended,
  'too_large': UploadFailure.tooLarge,
  'bad_envelope': UploadFailure.badEnvelope,
};

/// Codes of the Nabrila API that pass when the team's plan allows it again:
/// the month resets on the 1st (UTC) or the team upgrades, or picks the app
/// again after a downgrade (D38).
const Map<String, UploadFailure> _waitForPlan = {
  'quota': UploadFailure.quota,
  // 403 after a downgrade left the app outside its plan, or the workspace
  // is frozen (AUD-15, migration 0042).
  'plan_limit': UploadFailure.planLimit,
};

/// The longest `Retry-After` taken as said: a month's reset is never further
/// away than 31 days. Other codes wait an hour at most.
const Duration _longestPlanWait = Duration(days: 32);

final RegExp _intRetryAfter = RegExp(r'^[+-]?\d+$');

DateTime _nextMonthUtc(DateTime now) {
  final utc = now.toUtc();
  return DateTime.utc(utc.year, utc.month + 1);
}

/// Fallback when a proxy drops `Retry-After`; matches `uploadRetryAfter` in
/// `src/lib/engine/report-rules.ts` and `packages/nabrila-core-js/src/upload-failure.ts`.
int? _uploadRetryAfter(String code, int status, DateTime now) {
  switch (code) {
    case 'rate_limited':
      return 60;
    case 'app_cap':
      return 3600;
    case 'quota':
      final utc = now.toUtc();
      final ms = _nextMonthUtc(utc).difference(utc).inMilliseconds;
      return math.max(1, (ms + 999) ~/ 1000);
    case 'plan_limit':
      return 86400;
    default:
      return status == 503 ? 30 : null;
  }
}

String _headerValue(Map<String, String> headers, String lowerName) {
  final direct = headers[lowerName];
  if (direct != null) return direct;
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == lowerName) return entry.value;
  }
  return '';
}

UploadException _failure(http.Response response, DateTime now) {
  // The contract says `{"error": "<code>"}`; `reason` is accepted too.
  String? code;
  try {
    final body = jsonDecode(utf8.decode(response.bodyBytes));
    if (body is Map) {
      final value = body['error'] ?? body['reason'];
      if (value is String) code = value;
    }
  } on Object {
    code = null;
  }
  final status = response.statusCode;
  final plan = _waitForPlan[code];
  final ceiling = plan == null ? 3600 : _longestPlanWait.inSeconds;
  final header = _headerValue(response.headers, 'retry-after').trim();
  final int? seconds;
  if (_intRetryAfter.hasMatch(header)) {
    final parsed = int.tryParse(header);
    seconds = parsed ?? (header.startsWith('-') ? -1 : ceiling);
  } else {
    seconds = _uploadRetryAfter(code ?? '', status, now);
  }
  final retryAfter = seconds == null || seconds < 0
      ? null
      : Duration(seconds: seconds.clamp(0, ceiling));
  final permanent = _permanent[code];
  if (permanent != null) {
    return UploadException(permanent, status, retryAfter, true);
  }
  if (plan != null) return UploadException(plan, status, retryAfter);
  // Anything else did not come from the API's own refusals: it is told as
  // a server problem and retried.
  final failure = status == 429 || code == 'rate_limited'
      ? UploadFailure.rateLimited
      : UploadFailure.server;
  return UploadException(failure, status, retryAfter);
}

/// Reads the JSON config with the app key.
Future<http.Response> getConfig(http.Client client, Uri url, String appKey) =>
    _send(
      client,
      'GET',
      url,
      appKey,
      const [],
      contentType: 'application/json',
    );
