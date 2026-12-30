import 'dart:convert';

import 'events.dart' show clip;
import 'redaction.dart';

/// Preview of a body with its secrets redacted: a text, or the map or list a
/// client already decoded. Null when it has none, or when it is not JSON.
String? bodyPreview(Object? body) {
  if (body is String?) return sanitizeBody(body);
  try {
    return (_Walk()..write(body)).preview;
  } on Object {
    return null;
  }
}

/// The redacted JSON of [root], as far as the preview shows it: how
/// [sanitizeBody] reads a text it could parse.
String redactedJson(Object? root) =>
    (_Walk(parsed: true)..write(root))._clean.toString();

/// Finds `sanitizeBody(jsonEncode(body))` without writing the whole body out
/// to read it back.
///
/// [sanitizeBody] reads JSON in two ways: what it can parse, value by value,
/// and what is over [maxParsedBody], as the text of its first characters.
/// The first is this same walk, [parsed]: the size is known, so it only makes
/// [_clean]. The second can differ, as it reads a name together with what
/// follows it, as in `"a=b": …`. So the walk stops early only while every
/// string so far reads the same both ways, and then the size of the body does
/// not matter. After one that may not, it goes on until the size is known.
class _Walk {
  _Walk({this.parsed = false}) : _sameBothWays = !parsed;

  final bool parsed;

  /// Enough redacted characters for the second way to keep its first try at
  /// or after this point. The margin is for what follows the last character
  /// it can be cut at: a number and [_maxDepth] brackets.
  static const int _enough = trustedPreview + 200;
  static const int _maxDepth = 64;

  /// The second way tries [firstHead], then twice as much, up to 16 times:
  /// a walk that stopped by half of that has a try that covers it.
  static const int _maxRead = firstHead * 8;

  /// The body as `jsonEncode` writes it, and the same with values redacted.
  final StringBuffer _raw = StringBuffer();
  final StringBuffer _clean = StringBuffer();

  final Set<Object> _parents = Set.identity();
  bool _sameBothWays;
  bool _done = false;

  /// A map that is not a plain one can hold a name twice: read back, only the
  /// last value stays.
  bool _repeated = false;

  String? get preview => _repeated || _raw.length > maxParsedBody
      ? sanitizeBody(_raw.toString())
      : clip(_clean.toString(), maxBodyPreview);

  /// Whether nothing written to [_clean] from here on would be shown.
  bool get _full => _clean.length > (_sameBothWays ? _enough : maxBodyPreview);

  bool _more() {
    if (parsed) return !_full;
    if (_done || _raw.length > maxParsedBody) return false;
    _done = _sameBothWays && _clean.length > _enough && _raw.length <= _maxRead;
    return !_done;
  }

  void _writeRaw(String text) {
    if (!parsed) _raw.write(text);
  }

  void _put(String text, bool hidden) {
    _writeRaw(text);
    if (!hidden) _clean.write(text);
  }

  /// Writes [value], only to [_raw] when it is [hidden] by its name.
  void write(Object? value, {bool hidden = false}) {
    if (value is String) {
      _writeText(clip(value, maxParsedBody), hidden);
    } else if (value == null || value is num || value is bool) {
      _put(jsonEncode(value), hidden);
    } else if (value is! List && value is! Map) {
      write((value as dynamic).toJson(), hidden: hidden);
    } else {
      if (!_parents.add(value)) throw JsonCyclicError(value);
      if (_parents.length > _maxDepth) _sameBothWays = false;
      if (value is List) {
        _put('[', hidden);
        for (var i = 0; i < value.length && _more(); i++) {
          if (i > 0) _put(',', hidden);
          write(value[i], hidden: hidden);
        }
        _put(']', hidden);
      } else {
        _writeMap(value as Map, hidden);
      }
      _parents.remove(value);
    }
  }

  void _writeMap(Map<Object?, Object?> map, bool hidden) {
    final names = parsed || hidden || _full ? null : <String>{};
    _put('{', hidden);
    var comma = '';
    for (final entry in map.entries) {
      if (!_more()) break;
      final name = entry.key as String;
      final encoded = jsonEncode(name);
      _writeRaw('$comma$encoded:');
      if (!hidden) {
        final shown = redactKey(name);
        _clean.write('$comma${shown == name ? encoded : jsonEncode(shown)}:');
      }
      comma = ',';
      if (names != null && !names.add(name)) _repeated = true;
      if (hidden || _full) {
        write(entry.value, hidden: true);
        continue;
      }
      _sameBothWays =
          _sameBothWays &&
          !_repeated &&
          encoded.length == name.length + 2 &&
          !_mayRunOn(name) &&
          !mayHoldLoneCredential(name) &&
          redactText(name) == name;
      final secret = isSensitiveName(name);
      if (!secret || !parsed) write(entry.value, hidden: secret);
      if (secret) _clean.write('"$redacted"');
    }
    _put('}', hidden);
  }

  void _writeText(String text, bool hidden) {
    final encoded = jsonEncode(text);
    _writeRaw(encoded);
    if (hidden || _full || _raw.length > maxParsedBody) return;
    final redactedText = redactText(text);
    final clean = redactedText == text ? encoded : jsonEncode(redactedText);
    _clean.write(clean);
    _sameBothWays = _sameBothWays && _readsAsText(text, encoded, clean);
  }

  /// Whether [encoded], redacted as part of a longer text, gives [clean] and
  /// leaves what comes after it alone.
  ///
  /// Only two things go on past the closing quote: the value of a sensitive
  /// `name:` or `name=`, and the file of a `data:` URL. A text with a name like
  /// that is not trusted: with one more character in it and a quote after it,
  /// there is a value to redact. Neither is one with `data:`, in any case.
  static bool _readsAsText(String text, String encoded, String clean) {
    if (mayHoldLoneCredential(text)) return false;
    if (_mayRunOn(text)) {
      if (clean != encoded || _hasData(text)) return false;
      final inside = encoded.substring(0, encoded.length - 1);
      final longer = '${inside}x","\'"';
      return redactText(longer) == longer;
    }
    return encoded.length == text.length + 2 || redactText(encoded) == clean;
  }

  static bool _mayRunOn(String text) =>
      text.contains(':') || text.contains('=') || text.contains('%');

  /// `data:` or `data%3a`.
  static bool _hasData(String text) {
    for (var i = 4; i < text.length; i++) {
      final c = text.codeUnitAt(i);
      if ((c == 0x3a /* : */ || c == 0x25 /* % */ ) &&
          text.substring(i - 4, i).toLowerCase() == 'data') {
        return true;
      }
    }
    return false;
  }
}
