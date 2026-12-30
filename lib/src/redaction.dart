import 'dart:convert';

import 'events.dart' show clip;

/// Placeholder that replaces anything sensitive before it leaves memory.
const String redacted = '[REDACTED]';

const int _maxBodyPreview = 8000;

/// Most of a body that is read for its preview.
const int maxParsedBody = 200000;
const int _maxHeaders = 50;
const int _maxHeaderValue = 1000;

/// How far the comma that ends the header of a `data:` URL is looked for.
const int _maxDataHeader = 256;

/// How far past what is kept a long text is still read, so a secret at the
/// edge is seen whole.
const int _cutMargin = 4096;

/// A cut body must give this much past the preview before its first
/// characters can be trusted.
const int _cutSlack = 1000;

/// For the preview of a decoded body: how much is kept, how much of a cut body
/// is redacted first, and what that must leave.
const int maxBodyPreview = _maxBodyPreview;
const int firstHead = _maxBodyPreview + _cutMargin;
const int trustedPreview = _maxBodyPreview + _cutSlack;
const int _maxCachedNames = 256;
const int _maxCachedNameLength = 64;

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

/// The same header and key names come back on every call.
final Map<String, bool> _judged = {};

/// True for names like `Authorization`, `access_token`, `x-api-key`,
/// `JSESSIONID`, `cvv` or the `X-Amz-Signature` of a presigned URL.
bool isSensitiveName(String name) {
  if (name.length > _maxCachedNameLength) return _judgeName(name);
  final known = _judged[name];
  if (known != null) return known;
  final sensitive = _judgeName(name);
  if (_judged.length >= _maxCachedNames) _judged.clear();
  return _judged[name] = sensitive;
}

bool _judgeName(String name) {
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

final RegExp _mediaType = RegExp(r'^[\w.+-]+/[\w.+-]+');
final RegExp _base64Mark = RegExp(r';base64$', caseSensitive: false);

/// A `data:` URL is the file itself (a photo, with where it was taken): only
/// its type is kept. [rest] is what follows `data:`.
String _sanitizeDataUrl(String rest) {
  final head = clip(rest, _maxDataHeader);
  final comma = head.indexOf(',');
  if (comma < 0) return 'data:$redacted';
  final header = head.substring(0, comma);
  final type = (_mediaType.stringMatch(header) ?? '')
      .split('/')
      .map(redactPathSegment)
      .join('/');
  final base64 = _base64Mark.hasMatch(header) ? ';base64' : '';
  return 'data:${redactText(type)}$base64,$redacted';
}

/// Drops user info and fragment, and redacts sensitive query values.
String sanitizeUrl(Uri uri) {
  if (uri.isScheme('data')) return _sanitizeDataUrl(uri.path);
  final query = uri.hasQuery
      ? uri.query.split('&').map((p) => _redactPair(p, query: true)).join('&')
      : null;
  final origin = Uri(
    scheme: uri.scheme,
    host: uri.host,
    port: uri.hasPort ? uri.port : null,
  ).toString();
  // Built by hand: `Uri(path:)` would escape the brackets of the marker.
  final base = '$origin${uri.path.split('/').map(redactPathSegment).join('/')}';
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
String redactPathSegment(String segment) {
  String text;
  try {
    text = Uri.decodeComponent(segment);
  } on Object {
    text = segment;
  }
  return _looksLikeSecret(text) ? redacted : segment;
}

String _decodeQuery(String raw) {
  try {
    return Uri.decodeQueryComponent(raw);
  } on Object {
    return raw;
  }
}

/// `name=value` with the value redacted when the name is sensitive or the
/// value carries PII/credentials. A name that is not valid percent-encoding
/// is judged as written.
String _redactPair(String pair, {bool query = false}) {
  final eq = pair.indexOf('=');
  if (eq < 0) {
    final decoded = _decodeQuery(pair);
    return _looksLikeSecret(decoded) ? redacted : pair;
  }
  final raw = pair.substring(0, eq);
  final name = _decodeQuery(raw);
  final sensitive =
      isSensitiveName(name) ||
      (query && _sensitiveQueryNames.contains(name.toLowerCase()));
  if (sensitive) return '$raw=$redacted';
  final rawValue = pair.substring(eq + 1);
  final value = _decodeQuery(rawValue);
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
  const dummy = 'https://nabrila.invalid';
  final prefixes = trimmed.startsWith('/')
      ? [if (trimmed.startsWith('//')) 'https:', dummy]
      : const [''];
  for (final prefix in prefixes) {
    final uri = Uri.tryParse('$prefix$trimmed');
    if (uri == null || !uri.hasScheme || uri.host.isEmpty) continue;
    try {
      return sanitizeUrl(uri).substring(prefix.length);
    } on Object {
      break;
    }
  }
  return redactText(value);
}

/// Preview of a body with sensitive JSON keys and form fields redacted.
/// Opt-in only: the integrations never call this unless `captureBodies`.
/// A body that is not JSON or a form (or JSON cut short because it is too
/// large) is still cleaned with [redactText].
String? sanitizeBody(String? body) {
  if (body == null || body.isEmpty) return null;
  final text = clip(body, maxParsedBody);
  final first = text.trimLeft();
  final jsonLike = first.startsWith('{') || first.startsWith('[');
  String result;
  try {
    // An object or array that does not end as one cannot parse: not worth
    // trying on a long body.
    if (jsonLike && !_jsonCloser.hasMatch(text.trimRight())) {
      throw const FormatException('cut JSON');
    }
    result = _redactedJson(jsonDecode(text));
  } on Object {
    // JSON cut at the preview limit does not parse: its pairs are still
    // cleaned, and every fallback goes through [redactText] last.
    final shape = jsonLike
        ? _BodyShape.json
        : _looksLikeForm(text)
        ? _BodyShape.form
        : _BodyShape.text;
    result = _redactedHead(text, shape, text.length < body.length);
  }
  return clip(result, _maxBodyPreview);
}

final RegExp _jsonCloser = RegExp(r'[}\]]$');

/// The first [_maxBodyPreview] characters of the redacted JSON, as
/// `jsonEncode` writes it, without walking what would be cut off anyway.
String _redactedJson(Object? root) {
  final out = StringBuffer();
  void write(Object? value) {
    if (value is String) {
      out.write(jsonEncode(redactText(value)));
    } else if (value is List) {
      out.write('[');
      for (var i = 0; i < value.length && out.length <= _maxBodyPreview; i++) {
        if (i > 0) out.write(',');
        write(value[i]);
      }
      out.write(']');
    } else if (value is Map) {
      out.write('{');
      var comma = '';
      for (final entry in value.entries) {
        if (out.length > _maxBodyPreview) break;
        final key = '${entry.key}';
        out.write('$comma${jsonEncode(key)}:');
        comma = ',';
        if (isSensitiveName(key)) {
          out.write(jsonEncode(redacted));
        } else {
          write(entry.value);
        }
      }
      out.write('}');
    } else {
      out.write(jsonEncode(value));
    }
  }

  write(root);
  return out.toString();
}

enum _BodyShape { json, form, text }

String _redactShape(String text, _BodyShape shape, bool truncated) =>
    switch (shape) {
      _BodyShape.json => _redact(_redactJsonPairs(text), truncated),
      _BodyShape.text => _redact(text, truncated),
      _BodyShape.form => _redact(
        text.split('&').map(_redactPair).join('&'),
        truncated,
      ),
    };

/// Cleans as much of a long body as the preview needs, more when redaction
/// leaves it short.
String _redactedHead(String text, _BodyShape shape, bool clipped) {
  for (var size = _maxBodyPreview + _cutMargin; size < text.length; size *= 2) {
    final end = _safeCut(text, size, form: shape == _BodyShape.form);
    if (end < _maxBodyPreview) {
      continue;
    }
    final out = _redactShape(text.substring(0, end), shape, true);
    if (out.length >= _maxBodyPreview + _cutSlack) return out;
  }
  // The HTTP wrapper may have stopped at 64 KiB, even inside a UTF-8 character.
  final possiblyCut =
      clipped ||
      text.length >= 65535 ||
      (text.length >= 21844 && utf8.encode(text).length >= 65532);
  if (!possiblyCut) return _redactShape(text, shape, false);
  final end = _safeCut(text, text.length, form: shape == _BodyShape.form);
  return _redactShape(text.substring(0, end) + redacted, shape, true);
}

/// Characters no JWT, email or credential holds: a text can be cut after one.
bool _isCutPoint(int c) => _isBareStop(c) || _isQuote(c);

/// The end of the longest head of [text] within [limit] that does not split a
/// token.
int _safeCut(String text, int limit, {bool form = false}) {
  for (var i = limit - 1; i >= 0; i--) {
    final c = text.codeUnitAt(i);
    if (form ? c == 0x26 /* & */ : _isCutPoint(c)) return i + 1;
  }
  return 0;
}

/// The first [max] characters of `redactText(text)`, reading only a little
/// more than that. What follows the last safe place to cut is never shown: it
/// may be half of a secret.
String redactHead(String text, int max) {
  final limit = max + _cutMargin;
  if (text.length <= limit) return clip(redactText(text), max);
  final head = text.substring(0, _safeCut(text, limit));
  return clip('${_redact(head, true)}$redacted', max);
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
    for (var q = start; q < n; q++) {
      final c = text.codeUnitAt(q);
      if (c == 0x22 /* " */ ) {
        q = _scanJsonStringEnd(text, q);
        if (q < 0) return n;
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

final RegExp _authScheme = RegExp(
  r'\b(Bearer|Basic)\s+[A-Za-z0-9\-._~+/]{8,}=*',
  caseSensitive: false,
);

/// A JWT, or a run that starts like one and has no such end. Every later `eyJ`
/// of that run ends at the same place, so none of them is a JWT either: the run
/// is taken whole and left as it is. With the end required, each `eyJ` was tried
/// again, 9 s for 64,000 characters of `eyJ-eyJ-…`. Only a JWT holds a dot.
final RegExp _jwtOrRun = RegExp(
  r'\beyJ[A-Za-z0-9_-]{5,}(?:\.[A-Za-z0-9_-]*(?:\.[A-Za-z0-9_-]*)+)?',
);

String _redactJwt(Match match) {
  final run = match[0]!;
  return run.contains('.') ? redacted : run;
}

/// A match starts only where a run of local-part characters starts: without
/// the lookbehind, a long run with no `@` (a base64 or padded body) was
/// rescanned from every position, 44 s for 200 KB on the app's isolate.
final RegExp _email = RegExp(
  r'(?<![A-Za-z0-9._%+\-])[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,}',
);

final RegExp _cookie = RegExp('cookie', caseSensitive: false);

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

bool _isQuote(int c) => c == 0x22 /* " */ || c == 0x27 /* ' */;
bool _isOpener(int c) => c == 0x5b /* [ */ || c == 0x7b /* { */;

/// How many strings deep the quote at [at] is, in JSON kept as text in other
/// JSON: `"` is 0, `\"` is 1 and `\\\"` is 2. An escaped backslash before it
/// does not count.
int _depthOf(String text, int at, int from) {
  var run = 0;
  while (at - run > from && text.codeUnitAt(at - run - 1) == 0x5c /* \ */ ) {
    run++;
  }
  var depth = 0;
  while (run.isOdd) {
    depth++;
    run >>= 1;
  }
  return depth;
}

/// Where the value with no quotes that begins at [start] ends.
int _scanBareEnd(String text, int start) {
  var j = start;
  while (j < text.length && !_isCutPoint(text.codeUnitAt(j))) {
    j++;
  }
  return j;
}

/// Where the quote at [at], [depth] strings deep, begins: at the backslashes
/// that make it so.
int _openingOf(int at, int depth) => at - ((1 << depth) - 1);

/// Where the string that opens with the quote at [start] ends, after its
/// closing one, or -1. When it was cut, the string around it ends first: then
/// right before that.
int _scanQuotedEnd(String text, int start, int depth) {
  final quote = text[start];
  for (
    var j = text.indexOf(quote, start + 1);
    j >= 0;
    j = text.indexOf(quote, j + 1)
  ) {
    final at = _depthOf(text, j, start + 1);
    if (at == depth) return j + 1;
    if (at < depth) return _openingOf(j, at);
  }
  return -1;
}

/// Where the list or object that opens at [start] ends. When it was cut, right
/// before the string around it ends ([depth] strings deep), or the end of the
/// text.
int _scanNestedEnd(String text, int start, int depth) {
  var open = 0;
  for (var j = start; j < text.length; j++) {
    final c = text.codeUnitAt(j);
    if (_isQuote(c)) {
      final at = _depthOf(text, j, start);
      if (at < depth) return _openingOf(j, at);
      final end = _scanQuotedEnd(text, j, at);
      if (end < 0) return text.length;
      j = end - 1;
    } else if (_isOpener(c)) {
      open++;
    } else if (c == 0x5d /* ] */ || c == 0x7d /* } */ ) {
      open--;
      if (open == 0) return j + 1;
    }
  }
  return text.length;
}

/// Linear O(N) redaction of the values in `name=value`, `name: value` and
/// `"name": "value"`, anchored on `:` and `=`. What the value of any other name
/// holds is read too: a URL, or JSON kept as text. Returns [text] untouched when
/// nothing changes. With [truncated], a sensitive value whose closing quote was
/// cut off is redacted to the end.
String _redactPairs(String text, bool truncated) {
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
    final quote = nameEnd > cursor ? text.codeUnitAt(nameEnd - 1) : 0;
    var depth = 0;
    if (_isQuote(quote)) {
      nameEnd--;
      depth = _depthOf(text, nameEnd, cursor);
      nameEnd = _openingOf(nameEnd, depth);
    }
    var nameStart = nameEnd;
    while (nameStart > cursor &&
        nameEnd - nameStart < 64 &&
        _isNameChar(text.codeUnitAt(nameStart - 1))) {
      nameStart--;
    }
    final opened =
        !_isQuote(quote) ||
        (nameStart > cursor && text.codeUnitAt(nameStart - 1) == quote);
    cursor = sep + 1;
    if (nameEnd - nameStart < 2 || !opened) continue;
    final name = text.substring(nameStart, nameEnd);
    if (!isSensitiveName(name)) continue;

    var valStart = cursor;
    while (valStart < n && _isPairWs(text.codeUnitAt(valStart))) {
      valStart++;
    }
    if (valStart >= n) break;
    if (text.startsWith(redacted, valStart)) {
      cursor = valStart + redacted.length;
      continue;
    }

    var open = valStart;
    while (open < n && text.codeUnitAt(open) == 0x5c /* \ */ ) {
      open++;
    }
    int valEnd;
    var wrap = '';
    if (open < n && _isQuote(text.codeUnitAt(open))) {
      wrap = text.substring(valStart, open + 1);
      valEnd = _scanQuotedEnd(text, open, _depthOf(text, open, valStart));
      if (valEnd < 0 && truncated) {
        valEnd = n;
      } else if (valEnd < 0) {
        valEnd = open + 1;
        while (valEnd < n && !_isBareStop(text.codeUnitAt(valEnd))) {
          valEnd++;
        }
      }
    } else if (name.toLowerCase().endsWith('authorization')) {
      // A credential can include spaces and comma-separated parameters.
      valEnd = valStart;
      while (valEnd < n && text[valEnd] != '\r' && text[valEnd] != '\n') {
        valEnd++;
      }
    } else if (_isOpener(text.codeUnitAt(valStart))) {
      valEnd = _scanNestedEnd(text, valStart, depth);
    } else {
      valEnd = _scanBareEnd(text, valStart);
      // One cookie after another: `Cookie: theme=dark; sid=abc`.
      while (valEnd < n &&
          text.codeUnitAt(valEnd) == 0x3b /* ; */ &&
          _cookie.hasMatch(name)) {
        do {
          valEnd++;
        } while (valEnd < n && _isPairWs(text.codeUnitAt(valEnd)));
        valEnd = _scanBareEnd(text, valEnd);
      }
      // The backslashes before a quote are of that quote.
      if (valEnd < n && _isQuote(text.codeUnitAt(valEnd))) {
        final at = _openingOf(valEnd, _depthOf(text, valEnd, valStart));
        valEnd = at < valStart ? valStart : at;
      }
    }
    if (valEnd <= valStart + wrap.length) continue;
    (out ??= StringBuffer())
      ..write(text.substring(outStart, valStart))
      ..write(wrap)
      ..write(redacted)
      ..write(wrap);
    outStart = valEnd;
    cursor = valEnd;
  }
  if (out == null) return text;
  out.write(text.substring(outStart));
  return out.toString();
}

/// Redacts what looks like a secret in free text (a log line, a body that
/// is not JSON): `Bearer …` and `Basic …` credentials, JWTs, emails, and the value
/// of any `name=value` or `name: value` whose name is sensitive.
String redactText(String text) => _redact(text, false);

String _redact(String text, bool truncated) {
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
  if (out.contains('eyJ')) out = out.replaceAllMapped(_jwtOrRun, _redactJwt);
  if (out.contains(':') || out.contains('=')) {
    out = _redactPairs(out, truncated);
  }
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
