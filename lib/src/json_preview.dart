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

/// Finds `sanitizeBody(jsonEncode(body))` without writing the whole body out
/// to read it back.
///
/// [sanitizeBody] reads JSON in two ways: what it can parse, value by value,
/// and what is over [maxParsedBody], as the text of its first characters.
/// They can differ: only the second hides an email used as a key. So the walk
/// stops early only while every string so far reads the same both ways, and
/// then the size of the body does not matter. After one that may not, it goes
/// on until the size is known.
class _Walk {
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
  bool _sameBothWays = true;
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
    if (_done || _raw.length > maxParsedBody) return false;
    _done = _sameBothWays && _clean.length > _enough && _raw.length <= _maxRead;
    return !_done;
  }

  void _put(String text, bool hidden) {
    _raw.write(text);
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
    final names = hidden || _full ? null : <String>{};
    _put('{', hidden);
    var comma = '';
    for (final entry in map.entries) {
      if (!_more()) break;
      final name = entry.key as String;
      final encoded = jsonEncode(name);
      _put('$comma$encoded:', hidden);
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
          !_hasPairs(name) &&
          redactText(name) == name;
      final secret = isSensitiveName(name);
      write(entry.value, hidden: secret);
      if (secret) _clean.write('"$redacted"');
    }
    _put('}', hidden);
  }

  void _writeText(String text, bool hidden) {
    final encoded = jsonEncode(text);
    _raw.write(encoded);
    if (hidden || _full || _raw.length > maxParsedBody) return;
    final redactedText = redactText(text);
    final clean = redactedText == text ? encoded : jsonEncode(redactedText);
    _clean.write(clean);
    _sameBothWays = _sameBothWays && _readsAsText(text, encoded, clean);
  }

  /// Whether [encoded], redacted as part of a longer text, gives [clean] and
  /// leaves what comes after it alone. The value of a `name:` or `name=` can
  /// go on past the closing quote, so a text with a sensitive one is not
  /// trusted: with one more character in it, there is a value to redact.
  static bool _readsAsText(String text, String encoded, String clean) {
    if (_hasPairs(text)) {
      final open = '${encoded.substring(0, encoded.length - 1)}x';
      return clean == encoded && redactText(open) == open;
    }
    return encoded.length == text.length + 2 || redactText(encoded) == clean;
  }

  static bool _hasPairs(String text) =>
      text.contains(':') || text.contains('=');
}
