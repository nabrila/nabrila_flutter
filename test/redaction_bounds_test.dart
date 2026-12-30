import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/events.dart' show clip;
import 'package:nabrila/src/redaction.dart';

const int _log = 4000;
const int _logEdge = _log + 4096;
const int _bodyEdge = 8000 + 4096;

// One of each kind, with the pieces that must never come out. The same cases
// as `nabrila-core-js/test/redaction-bounds.test.ts`.
const List<(String, String, List<String>)> _secrets = [
  (
    'JWT',
    'eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiI0MiJ9.c2lnbmF0dXJlMTIz',
    ['eyJhbG', 'eyJzdW', 'c2lnbm'],
  ),
  ('long token', 'Bearer q7Zk29LmPv81TtRw45XyBn03', ['q7Zk', 'Pv81', 'Bn03']),
  ('email', 'ana.perez@example.com', ['ana.pe', '@examp']),
  ('card', 'cvv_card="4111 2222 3333 4444"', ['4111', '2222', '4444']),
  ('password=', 'password=hunter2secret', ['hunter', 'secret']),
  (
    'quoted password with spaces',
    "password='correct horse, battery staple'",
    ['correct', 'horse', 'battery', 'staple'],
  ),
  (
    'sensitive JSON key',
    '{"api_key": "zz91 kk82, mm73"}',
    ['zz91', 'kk82', 'mm73'],
  ),
];

/// A text whose redaction is much shorter than it, so what sits at the edge
/// reaches the output.
String _padded(int at, String secret, String gap) {
  const head = 'token=';
  return '$head${'a' * (at - head.length - gap.length)}$gap$secret tail '
      '${'z ' * 6000}';
}

void main() {
  for (final (name, text, parts) in _secrets) {
    final half = text.length ~/ 2;
    final offsets = [-1, 0, 1, 3, 7, 9, 12, half, text.length, text.length + 1];
    test('a cut never shows half a secret: $name', () {
      for (final offset in offsets) {
        for (final gap in [' ', ', ', '\n', '"']) {
          final out = redactHead(_padded(_logEdge - offset, text, gap), _log);
          expect(out.length, lessThanOrEqualTo(_log));
          for (final part in parts) {
            expect(out, isNot(contains(part)), reason: 'log, $offset');
          }
        }
        for (final size in [_bodyEdge, _bodyEdge * 2]) {
          final out = sanitizeBody(_padded(size - offset, text, ' ')) ?? '';
          for (final part in parts) {
            expect(out, isNot(contains(part)), reason: 'body, $offset');
          }
        }
      }
    });
  }

  test('a clipped email never enters a preview after a long secret', () {
    for (final limit in [65536, maxParsedBody]) {
      final body =
          '{"token":"${'q' * (limit - 28)}","mail":"ana.perez@example.com"}';
      final preview = sanitizeBody(
        limit == 65536 ? body.substring(0, limit) : body,
      );
      expect(preview, contains(redacted));
      expect(preview, isNot(contains('ana.pere')));
    }
  });

  test('a quoted value longer than the window is redacted to its end', () {
    final text = 'password="${'open sesame ' * 2000}"';
    expect(redactHead(text, _log), 'password="$redacted"$redacted');
    expect(sanitizeBody(text), 'password="$redacted"');
    expect(
      sanitizeBody('password="${'open sesame ' * 20000}"'),
      'password="$redacted"',
    );
    expect(redactHead('x' * 1000000, _log), redacted);
  });

  test('the output is the same as redacting everything', () {
    const line =
        'user ana@example.com did thing number 42 with password=abc123 ok\n';
    for (final lines in [1, 50, 126, 400, 3000]) {
      final text = line * lines;
      expect(redactHead(text, _log), clip(redactText(text), _log));
      expect(sanitizeBody(text), clip(redactText(clip(text, 200000)), 8000));
    }
    for (final rows in [1, 80, 1500, 4000]) {
      final row = {'id': 7, 'password': 'abc123', 'mail': 'ana@example.com'};
      final clean = {'id': 7, 'password': redacted, 'mail': redacted};
      final text = jsonEncode(List.filled(rows, row));
      final full = jsonEncode(List.filled(rows, clean));
      if (text.length <= 200000) {
        expect(sanitizeBody(text), clip(full, 8000));
      } else {
        expect(sanitizeBody(text)!.substring(0, 4000), full.substring(0, 4000));
      }
    }
  });

  // The only place to cut is the space at its end, so all of it is read: the
  // most a body may bring. When every `eyJ` was tried again to the end of its
  // run this took longer than the runner waits.
  test('a run of false JWT starts is read once', () {
    final run = '${'eyJ-' * (maxParsedBody ~/ 4 - 1)}eyJ ';
    expect(sanitizeBody(run), clip(run, 8000));
    expect(redactText(run), run);
    expect(redactText('${run}eyJhbGciOi.eyJzdWIi.c2ln'), '$run$redacted');
    expect(redactText('${run.trimRight()}hbGciOi.eyJzdWIi.c2ln'), redacted);
  });

  test('nothing of the file in a data: URL is kept, however long', () {
    final photo = '/9j/4AAQSkZJRgABAQ+A' * 50000;
    expect(
      sanitizeUrl(Uri.parse('data:image/jpeg;base64,$photo')),
      'data:image/jpeg;base64,$redacted',
    );
  });

  test('a JWT right after a line break is hidden in a body read as text', () {
    const jwt = 'eyJhbGciOi.eyJzdWIi.c2ln';
    final body = jsonEncode({
      'log': 'user 42\n$jwt\nend',
      'fill': 'z' * 200000,
    });
    expect(
      sanitizeBody(body),
      startsWith(r'{"log":"user 42\n[REDACTED]\nend"'),
    );
  });

  test('a value in quotes after a line break is hidden in a body read as '
      'text', () {
    final body = jsonEncode({
      'log': 'pin:\n"one two" ok\ntoken:\n[1, 2] ok\nCookie: a="x"; sid=abc',
      'fill': 'z' * 200000,
    });
    expect(
      sanitizeBody(body),
      startsWith(
        r'{"log":"pin:[REDACTED] ok\ntoken:[REDACTED] ok\nCookie: [REDACTED]",',
      ),
    );
  });

  // What the patterns for `data:` URLs, `Authorization: [a]` and empty names
  // could stumble on.
  for (final unit in [
    'data:',
    'data:;',
    'data%3A;',
    'data:a/b;',
    'data:a/b,',
    'data:a/b,<',
    'data:;base64,',
    'data:;base64,A\n',
    'data:;base64,AAAAAAAAAAAAAAAAA ',
    'authorization: [',
    'authorization: [a] ',
    'token: token: ',
    'token: password: " ',
    'authorization: [a] token:\n',
    "token:\ntoken: 'authorization: [a] ",
    'authorization: {a:\n',
    'token:\nCookie: a=1; ',
    r'\neyJaaaaa',
    r'\neyJaaaaa.',
    'Bearer\u00a0',
    'signature: data:a/b,c ',
    'signature: data:a/b;',
    'data:a/b;cookie=a="b",',
    'cookie:a="b";',
    'cookie: a="',
    r'cookie:a=\"b;',
    r'token:\n\"a ',
    r'token:\n[ ',
    r'cookie:\na="b";',
  ]) {
    test('200,000 characters of ${jsonEncode(unit)}', () {
      final text = unit * (maxParsedBody ~/ unit.length);
      expect(redactText(text).length, lessThanOrEqualTo(text.length * 2));
      expect(sanitizeBody(text)!.length, lessThanOrEqualTo(8000));
    });
  }
}
