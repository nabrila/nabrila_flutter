import 'dart:convert';

import 'events.dart' show clip;

/// Placeholder that replaces anything sensitive before it leaves memory.
const String redacted = '[REDACTED]';

const int _maxBodyPreview = 8000;
const int _maxParsedBody = 200000;
const int _maxHeaders = 50;
const int _maxHeaderValue = 1000;

final RegExp _sensitivePartsRe = RegExp(
  r'authorization|cookie|token|password|passwd|passcode|secret|api_key|api-key|apikey|private_key|private-key|privatekey|access_key|access-key|accesskey|session|credential|signature|jwt|bearer|csrf|xsrf|x-auth',
  caseSensitive: false,
);

/// Short names that are sensitive only as a whole word of the name, so
/// `pin_code` is redacted and `shipping` is not: one-time codes, card
/// codes and national IDs (Brazil, Argentina, Peru, Mexico, the US).
final RegExp _sensitiveWord = RegExp(
  r'^(?:otp|cvv|cvc|cpf|dni|curp|pin|ssn|sig)\d*$',
  caseSensitive: false,
);

/// Query names that carry a credential only in a URL: the OAuth `code` of
/// a callback and the `key` of APIs that take it there.
const Set<String> _sensitiveQueryNames = {'code', 'key'};

/// Headers whose value is a URL: they are cleaned like one, not dropped.
const Set<String> _urlHeaders = {'location', 'content-location', 'referer'};

bool _isLowerOrDigit(int c) =>
    (c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39);
bool _isUpper(int c) => c >= 0x41 && c <= 0x5a;
bool _isAlnum(int c) => _isLowerOrDigit(c) || _isUpper(c);

/// True for names like `Authorization`, `access_token`, `x-api-key`,
/// `JSESSIONID`, `cvv` or the `X-Amz-Signature` of a presigned URL.
bool isSensitiveName(String name) {
  if (_sensitivePartsRe.hasMatch(name)) return true;
  final n = name.length;
  var i = 0;
  while (i < n) {
    while (i < n && !_isAlnum(name.codeUnitAt(i))) {
      i++;
    }
    if (i >= n) break;
    final start = i;
    i++;
    while (i < n) {
      final c = name.codeUnitAt(i);
      if (!_isAlnum(c)) break;
      if (_isUpper(c) && _isLowerOrDigit(name.codeUnitAt(i - 1))) break;
      i++;
    }
    if (i - start >= 3 && _sensitiveWord.hasMatch(name.substring(start, i))) {
      return true;
    }
  }
  return false;
}

/// Drops user info and fragment, and redacts sensitive query values.
String sanitizeUrl(Uri uri) {
  final query = uri.hasQuery
      ? uri.query.split('&').map((p) => _redactPair(p, query: true)).join('&')
      : null;
  final origin = Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
  ).toString();
  // Built by hand: `Uri(path:)` would escape the brackets of the marker.
  final base = '$origin${uri.path.split('/').map(_redactSegment).join('/')}';
  return query == null ? base : '$base?$query';
}

final RegExp _longToken = RegExp(r'^[A-Za-z0-9_-]{24,}$');

/// A canonical UUID: a record id, what makes a request reproducible.
final RegExp _uuid = RegExp(
  r'^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$',
  caseSensitive: false,
);

final RegExp _hasDigit = RegExp('[0-9]');
final RegExp _hasLetter = RegExp('[A-Za-z]');
final RegExp _whitespace = RegExp(r'\s');

bool _looksLikeSecret(String text) {
  final token =
      _longToken.hasMatch(text) &&
      !_uuid.hasMatch(text) &&
      _hasDigit.hasMatch(text) &&
      _hasLetter.hasMatch(text);
  return token ||
      (text.startsWith('eyJ') && text.contains('.')) ||
      _email.hasMatch(text) ||
      _authScheme.hasMatch(text);
}

/// A path segment that is a credential or a person, not a route: a JWT
/// (`/reset/eyJ…`), a long mixed token (reset links, API keys) or an email.
/// `/api/v1/users/42/orders` and `/orders/<uuid>` stay as they are (SOL #3).
String redactPathSegment(String segment) => _redactSegment(segment);

String _redactSegment(String segment) {
  String text;
  try {
    text = Uri.decodeComponent(segment);
  } on Object {
    text = segment;
  }
  return _looksLikeSecret(text) ? redacted : segment;
}

/// `name=value` with the value redacted when the name is sensitive or the
/// value carries PII/credentials. A name that is not valid percent-encoding
/// is judged as written.
String _redactPair(String pair, {bool query = false}) {
  final eq = pair.indexOf('=');
  if (eq < 0) {
    String decoded;
    try {
      decoded = Uri.decodeQueryComponent(pair);
    } on Object {
      decoded = pair;
    }
    return _looksLikeSecret(decoded) ? redacted : pair;
  }
  final raw = pair.substring(0, eq);
  String name;
  try {
    name = Uri.decodeQueryComponent(raw);
  } on Object {
    name = raw;
  }
  final sensitive =
      isSensitiveName(name) ||
      (query && _sensitiveQueryNames.contains(name.toLowerCase()));
  if (sensitive) return '$raw=$redacted';
  final rawValue = pair.substring(eq + 1);
  String value;
  try {
    value = Uri.decodeQueryComponent(rawValue);
  } on Object {
    value = rawValue;
  }
  return _looksLikeSecret(value) ? '$raw=$redacted' : pair;
}

/// Sensitive headers become [redacted]; at most 50 are kept. A redirect's
/// `location` keeps its URL without the secrets in it.
Map<String, String> sanitizeHeaders(Map<String, Iterable<String>> headers) {
  final out = <String, String>{};
  for (final entry in headers.entries) {
    if (out.length >= _maxHeaders) break;
    final name = entry.key.toLowerCase();
    final joined = entry.value.join(', ');
    final value = isSensitiveName(name)
        ? redacted
        : _urlHeaders.contains(name)
        ? _sanitizeUrlText(joined)
        : redactText(joined);
    out[name] = clip(value, _maxHeaderValue);
  }
  return out;
}

String _sanitizeUrlText(String value) {
  final trimmed = value.trim();
  if (trimmed.startsWith('//')) {
    const prefix = 'https:';
    final uri = Uri.tryParse('$prefix$trimmed');
    if (uri != null && uri.host.isNotEmpty) {
      try {
        return sanitizeUrl(uri).substring(prefix.length);
      } on Object {
        return redactText(value);
      }
    }
  }
  if (trimmed.startsWith('/')) {
    const dummy = 'https://nabrila.invalid';
    final uri = Uri.tryParse('$dummy$trimmed');
    if (uri != null) {
      try {
        return sanitizeUrl(uri).substring(dummy.length);
      } on Object {
        return redactText(value);
      }
    }
  }
  final uri = Uri.tryParse(trimmed);
  if (uri == null || !uri.hasScheme || uri.host.isEmpty) {
    return redactText(value);
  }
  try {
    return sanitizeUrl(uri);
  } on Object {
    return redactText(value);
  }
}

/// Preview of a body with sensitive JSON keys and form fields redacted.
/// Opt-in only: the integrations never call this unless `captureBodies`.
/// A body that is not JSON or a form (or JSON cut short because it is too
/// large) is still cleaned with [redactText].
String? sanitizeBody(String? body) {
  if (body == null || body.isEmpty) return null;
  final text = clip(body, _maxParsedBody);
  String result;
  try {
    result = jsonEncode(_redactJson(jsonDecode(text)));
  } on Object {
    final first = text.trimLeft();
    final jsonLike = first.startsWith('{') || first.startsWith('[');
    // JSON cut at the preview limit does not parse: its pairs are still
    // cleaned, and every fallback goes through [redactText] last.
    result = jsonLike
        ? redactText(_redactJsonPairs(text))
        : _looksLikeForm(text)
        ? redactText(text.split('&').map(_redactPair).join('&'))
        : redactText(text);
  }
  return clip(result, _maxBodyPreview);
}

bool _isJsonWhitespace(int c) =>
    c == 0x20 || c == 0x09 || c == 0x0a || c == 0x0d;

int _scanJsonStringEnd(String text, int quoteStart) {
  var j = quoteStart + 1;
  while (j < text.length) {
    final c = text.codeUnitAt(j);
    if (c == 0x5c /* \ */ ) {
      j += 2;
      continue;
    }
    if (c == 0x22 /* " */ ) return j;
    j++;
  }
  return -1;
}

int _scanBrokenJsonValueEnd(String text, int start) {
  final n = text.length;
  final first = text.codeUnitAt(start);
  if (first == 0x22 /* " */ ) {
    final end = _scanJsonStringEnd(text, start);
    return end < 0 ? n : end + 1;
  }
  if (first == 0x7b /* { */ || first == 0x5b /* [ */ ) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var q = start; q < n; q++) {
      final c = text.codeUnitAt(q);
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == 0x5c /* \ */ ) {
          escaped = true;
        } else if (c == 0x22 /* " */ ) {
          inString = false;
        }
      } else if (c == 0x22 /* " */ ) {
        inString = true;
      } else if (c == 0x7b /* { */ || c == 0x5b /* [ */ ) {
        depth++;
      } else if (c == 0x7d /* } */ || c == 0x5d /* ] */ ) {
        depth--;
        if (depth == 0) return q + 1;
      }
    }
    return n;
  }
  var q = start;
  while (q < n) {
    final c = text.codeUnitAt(q);
    if (_isJsonWhitespace(c) ||
        c == 0x2c /* , */ ||
        c == 0x7d /* } */ ||
        c == 0x5d /* ] */ ) {
      break;
    }
    q++;
  }
  return q;
}

/// `"name": value` pairs of broken JSON with a sensitive name: the value is
/// a string (cut or not), a nested object/array (closed or cut), or a bare
/// scalar up to the next separator. Single-pass linear scan (immune to ReDoS).
String _redactJsonPairs(String text) {
  final n = text.length;
  final out = StringBuffer();
  var i = 0;
  while (i < n) {
    final quote = text.indexOf('"', i);
    if (quote < 0) {
      out.write(text.substring(i));
      break;
    }
    out.write(text.substring(i, quote));
    final strEnd = _scanJsonStringEnd(text, quote);
    if (strEnd < 0) {
      out.write(text.substring(quote));
      break;
    }
    final afterKey = strEnd + 1;
    var p = afterKey;
    while (p < n && _isJsonWhitespace(text.codeUnitAt(p))) {
      p++;
    }
    if (p < n && text.codeUnitAt(p) == 0x3a /* : */ ) {
      p++;
      while (p < n && _isJsonWhitespace(text.codeUnitAt(p))) {
        p++;
      }
      final rawName = text.substring(quote + 1, strEnd);
      if (p < n && isSensitiveName(rawName)) {
        final valEnd = _scanBrokenJsonValueEnd(text, p);
        if (valEnd > p) {
          out
            ..write(text.substring(quote, p))
            ..write('"$redacted"');
          i = valEnd;
          continue;
        }
      }
    }
    out.write(text.substring(quote, afterKey));
    i = afterKey;
  }
  return out.toString();
}

bool _looksLikeForm(String text) =>
    text.contains('=') && !text.contains(_whitespace);

Object? _redactJson(Object? value) {
  if (value is Map) {
    return {
      for (final e in value.entries)
        '${e.key}': isSensitiveName('${e.key}')
            ? redacted
            : _redactJson(e.value),
    };
  }
  if (value is List) return value.map(_redactJson).toList();
  if (value is String) return redactText(value);
  return value;
}

final RegExp _authScheme = RegExp(
  r'\b(Bearer|Basic)\s+[A-Za-z0-9\-._~+/]{8,}=*',
  caseSensitive: false,
);

final RegExp _jwt = RegExp(
  r'\beyJ[A-Za-z0-9_-]{5,}\.[A-Za-z0-9_-]*(?:\.[A-Za-z0-9_-]*)+',
);

/// A match starts only where a run of local-part characters starts: without
/// the lookbehind, a long run with no `@` (a base64 or padded body) was
/// rescanned from every position, 44 s for 200 KB on the app's isolate.
final RegExp _email = RegExp(
  r'(?<![A-Za-z0-9._%+\-])[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}',
);

final RegExp _authHint = RegExp(r'(?:bearer|basic)\s', caseSensitive: false);

bool _isPairWs(int c) => c == 0x20 || (c >= 0x09 && c <= 0x0d) || c == 0xa0;

bool _isNameChar(int c) =>
    (c >= 0x41 && c <= 0x5a) ||
    (c >= 0x61 && c <= 0x7a) ||
    (c >= 0x30 && c <= 0x39) ||
    c == 0x5f ||
    c == 0x2e ||
    c == 0x2d;

bool _isBareStop(int c) =>
    _isPairWs(c) ||
    c == 0x26 /* & */ ||
    c == 0x2c /* , */ ||
    c == 0x3b /* ; */ ||
    c == 0x7d /* } */ ||
    c == 0x5d /* ] */;

int _scanQuotedEnd(String text, int start, int quote) {
  var j = start + 1;
  while (j < text.length) {
    final c = text.codeUnitAt(j);
    if (c == 0x5c /* \ */ ) {
      j += 2;
      continue;
    }
    if (c == quote) return j;
    j++;
  }
  return -1;
}

/// Linear O(N) equivalent of matching `name=value` / `name: value` /
/// `"name": "value"` anchored on `:` and `=`. Returns [text] untouched when
/// nothing changes.
String _redactPairs(String text) {
  final n = text.length;
  var cursor = 0;
  var outStart = 0;
  StringBuffer? out;
  var nextColon = text.indexOf(':', 0);
  var nextEq = text.indexOf('=', 0);
  while (cursor < n) {
    if (nextColon >= 0 && nextColon < cursor) {
      nextColon = text.indexOf(':', cursor);
    }
    if (nextEq >= 0 && nextEq < cursor) nextEq = text.indexOf('=', cursor);
    final sep = nextColon < 0
        ? nextEq
        : nextEq < 0
        ? nextColon
        : nextColon < nextEq
        ? nextColon
        : nextEq;
    if (sep < 0) break;

    var nameEnd = sep;
    while (nameEnd > cursor && _isPairWs(text.codeUnitAt(nameEnd - 1))) {
      nameEnd--;
    }
    if (nameEnd <= cursor) {
      cursor = sep + 1;
      continue;
    }

    int nameStart;
    var nameEndIdx = nameEnd;
    final maybeQuote = text.codeUnitAt(nameEnd - 1);
    if (maybeQuote == 0x22 /* " */ || maybeQuote == 0x27 /* ' */ ) {
      nameEndIdx = nameEnd - 1;
      var p = nameEndIdx;
      while (p > cursor &&
          nameEndIdx - p < 64 &&
          _isNameChar(text.codeUnitAt(p - 1))) {
        p--;
      }
      final len = nameEndIdx - p;
      if (len < 2 || p <= cursor || text.codeUnitAt(p - 1) != maybeQuote) {
        cursor = sep + 1;
        continue;
      }
      nameStart = p;
    } else {
      var p = nameEnd;
      while (p > cursor &&
          nameEnd - p < 64 &&
          _isNameChar(text.codeUnitAt(p - 1))) {
        p--;
      }
      if (nameEnd - p < 2) {
        cursor = sep + 1;
        continue;
      }
      nameStart = p;
    }

    var valStart = sep + 1;
    while (valStart < n && _isPairWs(text.codeUnitAt(valStart))) {
      valStart++;
    }
    if (valStart >= n) break;

    final first = text.codeUnitAt(valStart);
    var valEnd = -1;
    var wrap = '';
    if (first == 0x22 /* " */ || first == 0x27 /* ' */ ) {
      wrap = first == 0x22 ? '"' : "'";
      final end = _scanQuotedEnd(text, valStart, first);
      if (end >= 0) {
        valEnd = end + 1;
      } else {
        var p = valStart + 1;
        while (p < n && !_isBareStop(text.codeUnitAt(p))) {
          p++;
        }
        if (p > valStart + 1) valEnd = p;
      }
    } else if (text.startsWith(redacted, valStart)) {
      valEnd = valStart + redacted.length;
    } else {
      var p = valStart;
      while (p < n) {
        final c = text.codeUnitAt(p);
        if (_isBareStop(c) || c == 0x22 || c == 0x27) break;
        p++;
      }
      if (p > valStart) valEnd = p;
    }

    if (valEnd < 0) {
      cursor = sep + 1;
      continue;
    }

    if (isSensitiveName(text.substring(nameStart, nameEndIdx))) {
      if (wrap.isNotEmpty ||
          !text.startsWith(redacted, valStart) ||
          valEnd != valStart + redacted.length) {
        out ??= StringBuffer();
        out
          ..write(text.substring(outStart, valStart))
          ..write(wrap)
          ..write(redacted)
          ..write(wrap);
        outStart = valEnd;
      }
    }
    cursor = valEnd;
  }
  if (out == null) return text;
  out.write(text.substring(outStart));
  return out.toString();
}

/// Redacts what looks like a secret in free text (a log line, a body that
/// is not JSON): `Bearer …` and `Basic …` credentials, JWTs, emails, and the value
/// of any `name=value` or `name: value` whose name is sensitive.
String redactText(String text) {
  if (text.isEmpty) return text;
  var out = text;
  if (out.length >= 14 &&
      (out.contains(' ') ||
          out.contains('\t') ||
          out.contains('\n') ||
          out.contains('\r')) &&
      _authHint.hasMatch(out)) {
    out = out.replaceAllMapped(_authScheme, (m) => '${m[1]} $redacted');
  }
  if (out.contains('eyJ')) out = out.replaceAll(_jwt, redacted);
  if (out.contains(':') || out.contains('=')) out = _redactPairs(out);
  if (out.contains('@')) out = out.replaceAll(_email, redacted);
  return out;
}

/// Whether a `Content-Type` is text worth previewing (JSON, forms, XML,
/// GraphQL, plain text). Images, video, PDFs and other binaries are not.
bool isTextContentType(String? value) {
  if (value == null) return false;
  final type = value.toLowerCase();
  return type.startsWith('text/') ||
      type.contains('json') ||
      type.contains('x-www-form-urlencoded') ||
      type.contains('xml') ||
      type.contains('graphql') ||
      type.contains('javascript');
}
