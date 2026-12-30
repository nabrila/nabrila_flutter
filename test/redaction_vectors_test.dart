import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nabrila/src/redaction.dart';

/// The same "in → out" cases the TypeScript core reads
/// (`packages/nabrila-core-js/test/fixtures/redaction.json`), so the two
/// SDKs redact a request the same way.
void main() {
  final cases = jsonDecode(
    File('test/fixtures/redaction.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  List<Map<String, dynamic>> group(String name) =>
      (cases[name] as List).cast<Map<String, dynamic>>();

  test('urls', () {
    for (final c in group('url')) {
      expect(
        sanitizeUrl(Uri.parse(c['in'] as String)),
        c['out'],
        reason: '${c['in']}',
      );
    }
  });

  test('headers', () {
    for (final c in group('headers')) {
      final input = (c['in'] as Map<String, dynamic>).map(
        (k, v) => MapEntry(k, (v as List).cast<String>()),
      );
      expect(sanitizeHeaders(input), c['out'], reason: '${c['in']}');
    }
  });

  test('a hostless network path falls back to a redacted relative URL', () {
    expect(
      sanitizeHeaders({
        'Location': ['///x?token=secret#hash'],
      }),
      {'location': '///x?token=[REDACTED]'},
    );
  });

  test('bodies', () {
    expect(sanitizeBody(null), isNull);
    expect(sanitizeBody('a' * 20000), hasLength(8000));
    for (final c in group('body')) {
      expect(sanitizeBody(c['in'] as String?), c['out'], reason: '${c['in']}');
    }
  });

  test('text', () {
    for (final c in group('text')) {
      expect(redactText(c['in'] as String), c['out'], reason: '${c['in']}');
    }
  });

  test('sensitive names', () {
    for (final c in group('name')) {
      expect(
        isSensitiveName(c['in'] as String),
        c['out'],
        reason: '${c['in']}',
      );
    }
  });

  test('text content types', () {
    for (final c in group('contentType')) {
      expect(
        isTextContentType(c['in'] as String?),
        c['out'],
        reason: '${c['in']}',
      );
    }
  });

  // Over 200 made-up texts, some of them broken, with a mark (`mk0z`) in each
  // value. `hidden` are the marks that some version kept out of the report: that
  // list only grows. `out` is what both SDKs answer now, and may change with
  // the rules.
  test('fuzz: nothing an earlier version hid is shown again', () {
    final fuzz = (jsonDecode(
      File('test/fixtures/redaction-fuzz.json').readAsStringSync(),
    ) as List).cast<Map<String, dynamic>>();
    expect(fuzz.length, greaterThan(100));
    for (final c in fuzz) {
      final out = redactText(c['in'] as String);
      for (final mark in (c['hidden'] as List).cast<String>()) {
        expect(out, isNot(contains(mark)), reason: '${c['in']}');
      }
      expect(out, c['out'], reason: '${c['in']}');
    }
  });
}
